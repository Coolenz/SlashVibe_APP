# Unified read layer

Physical reads converge into a star: a physical resource has one owner, and a new consumer only subscribes to a shared stream. It opens no loop and spawns no subprocess. This chapter is the authoritative text.

## Star Structure

Physical reads are organized as four columns: **physical resource → owner → shared stream → consumer**. A physical resource has exactly one owner, an Infrastructure component, and the owner publishes read results through the shared-stream ports. Business features subscribe to streams with zero direct IO. Without this convergence each new consumer would add its own watchers, resident loops and subprocesses over the same resources.

Four disciplines follow:

1. **Single ownership.** A physical resource has exactly one owner; a second feature that wants to read it subscribes to the stream.
2. **Shallowest common layer.** A shared stream carries only what every business needs in common: identity, name, time, path, line, probe evidence, raw connection push text. Business parse results are derived by consumers and do not enter the shared stream.
3. **The engine and the business do not know each other.** The engine knows only "read closure + cadence"; an owner knows only its own resource and stream ports; a consumer knows only stream ports.
4. **Read the native form.** The agent's native indexes are the only source of truth. SlashVibe builds no index or read state of its own.

## Four Kinds of Shared Streams (Port Families)

"Four kinds" classifies port families, not protocols. One owner can conform to several ports at once, which is where "one physical read, many derivations" lands: one agent's list owner delivers the manifest and the viewed signal from a single read, while another agent's viewed source delivers the viewed signal only.

| Stream | Deliverable | Port |
|---|---|---|
| Manifest snapshot stream | Session entries: identity, name, latest activity, path, archived flag | `SessionManifestSource`. `SessionManifestEntry` is idempotent, last-writer-wins, and produces no deletion marker. |
| Line increment stream | Complete new lines appended to an append-only file | `FileTailSource`, served by the tail pool (see [file read abstraction](mechanisms.md#file-read-abstraction-two-layers)). Subscribe by path and start offset. |
| Probe result stream | Per-session liveness evidence | `SessionLivenessEvidenceSource`. Push only; the immediate probe is on `LivenessEvidenceOwner`. |
| Connection stream | Pushes, broadcasts and request responses of a resident connection | `AgentQuotaSource`, the request ports of a resident connection |

- **The driving mode decides when to read; the stream shape decides what is delivered.** FSEvents is only a trigger and carries no data; after an event the owner re-reads the file and delivers the latest complete entry. Status-point data (index rows, registry JSON, GUI store JSON) delivers entry snapshots, and append-only logs deliver line increments. Cold-start batches, TTL reconciliation and the wrap-up of entries for exited processes are digested by the owner, so a polling source and an event source look the same to a consumer.

**Viewed signal.** Domain carries only the one-shot signal "the session has been viewed" (`SessionViewedEvent`: sessionID and viewedAt) and synthesizes no `hasUnread`. The signal source is the Infrastructure port `SessionViewedSource`; each agent implements it by diffing an on-disk state that the GUI writes when the user views a session (see the Viewed signal sections of the agent chapters).

- **Pipeline**: the agents' viewed sources → `SessionViewedFanout` (Application; a stateless fan-in and fan-out that conforms to `MonitoringLifecycle` and keeps its subscription resident, because a source's stream can be subscribed once) → consumers.
- **Consumers today**: one. The Agent Island's debug unread tracker `IslandUnreadTracker` uses the signal as a stand-in for the device: a completion lights the dot, a viewed signal clears it, and the dot goes when the session leaves the snapshot. No host-to-device link carries the viewed signal; the device keeps its own read state.
- **Best-effort contract**: the signal is not cached and not replayed, and a loss on disconnect is not compensated. An unread dot then stays lit until the next signal or the session's own interaction (a jump or the next navigation) clears it.
- **Known gap**: a session with no on-disk viewed state, such as a local CLI session, clears only on a jump.

## Title Rules

The title is the session's current name held by the agent, delivered with the manifest entry and refreshed continuously. A manual rename arrives with the next FSEvents or TTL re-delivery; ingress lands it as a descriptor observation, and the reducer merges it into the already-built session last-writer-wins. Taking the first value at card creation only breaks the contract.

The title refresh of a tracked session passes the agent-program-running gate: a rename that arrived after the agent program exited would otherwise be lost for good (the gate is under [Unified admission and lifecycle](#unified-admission-and-lifecycle)). The contract surface is the `SessionManifestEntry` semantic convention and `PersistedSessionOwner`. Each agent's title source is stated in its landing chapter.

## Discovery Responsibility Split (by Session Entry Point)

A session reaches SlashVibe through several entry points, and each names the native index that discovers it: the GUI's session list, the CLI's live-session index, sub-agent threads and history. The read layer reads those native indexes only. Each agent's Discovery section states which index serves which entry point: [Codex](agents/codex.md#discovery), [Claude](agents/claude.md#discovery), [OpenCode](agents/opencode.md#discovery), [Grok Bot](agents/grok-bot.md#discovery).

Two rules hold for every agent:

- Sub-agent threads follow their main session and are filtered at the source, so no sub-agent row builds a session card of its own.
- History for which the agent keeps no native index is not provided. SlashVibe enumerates no directory tree to rebuild it.

## Unified Tick Engine and Read Scope

- **Unified tick engine.** `AgentReadTickEngine` (Infrastructure, no Domain port) is registered at Composition assembly with "read closure + cadence + phase", staggered within a tick to avoid an IO storm. FSEvents sources sit outside the engine and feed the same stream ports. The engine parses no data, knows no session and holds no business truth.
- **No resident directory-tree scanning.** Runtime discovery goes through the native indexes, and `RolloutFileLocator` is the shared primitive for reverse location.
- **Tokens and prompts are provider-defined, tracker-normalized.** Each agent contributes a `UsageProvider` (`id`, manifest sources, tail pool, line reader); the reader reduces one line to a `UsageSignal` — additive usage or a cumulative running total — plus `isHumanPrompt`. `SessionTokenUsageTracker` subscribes to every provider, adds additive signals, differences cumulative ones per session (the first sighting is the baseline), and writes each batch to `token_monthly_usage` keyed by provider id. Claude and Codex are the two providers wired today; a new agent adds a reader and a descriptor, not a tracker case.
- **Counting scope is the runtime observation window.** `SessionTokenUsageTracker` joins at `FileTailStart.joinAtEnd`, replays no history and backfills nothing: lines produced while the app is offline are not counted. Consent gates each provider id: turning it off releases that provider's follows, and turning it on resumes from the end without backfill.
- **Prompt counting is the agent's reader rule.** The tracker counts `isHumanPrompt` signals and applies no agent-specific filter. Current readers: Claude counts human prompt lines (non-sidechain, not `tool_result`, has `promptId`, origin absent or `kind == human`, not an interruption line); Codex counts `event_msg/user_message` with a non-empty message and the `UserMessage` item of `event_msg/item_completed` (text from `item.content[].text`; `task_started`/`turn_started` carry no text; `response_item` role=user mirror lines are injected noise). An async question answer counts as a user message.
- **Known gaps are accepted.** A few lines in the tail gap and in the compaction-rename resubscription gap are not counted; when a transcript is truncated in place the pool replays the whole file and additive counting double-counts (not expected under append-only semantics). The store, its schema and the dashboard surfaces are in [usage stats](../../App/usage-stats-system.md).
- **Tail pool subscription.** Each subscriber gets the start point it asked for: a lagging cursor is caught up in one chunked read, an ahead cursor is delivered once the pool passes it, and `joinAtEnd` starts at the current end. The physical read is shared and done once.

## Unified Admission and Lifecycle

The time criterion is unified along the whole chain on "real turn activity". Admission and lifecycle live on the Domain protocol surface; how many sessions to show and in what order belongs to the presentation layer.

- **`MonitoringLifecycle`** has three phases, one definition across the repo: `activate` (activate or resume, idempotent, re-attach without rebuild), `deactivate` (gate pause: stop all IO drivers, keep in-memory state and outward streams) and `shutdown` (process-level termination: release resources, finish streams, irreversible). The orchestration layer numbers generations to recognize and discard stale deactivation requests.
- **The vocabulary is uniform across the stack**: the IPC lane, quota, `HookTransport`, the evidence source, the tick engine, `DirectoryEventWatcher`, the bridge ingress and the writeback coordinator all follow it. Three parts keep two phases only, activate and deactivate, because stream termination ends them: `SessionLivenessScanner`, the Island overlay and `IslandUnreadTracker`. `SessionViewedFanout` has all three, with an empty `deactivate`: the viewed sources stop by themselves during a gate pause. The runtime's own `start()`, `suspend()` and `shutdown()` are the orchestration entries of the login gate and are not component phases.
- **`ManifestReconciliation`**: `reconcile()` is an idempotent TTL re-delivery. It self-heals FSEvents events that were lost and re-evaluates the gate for a tool opened later.
- **The agent-program-running gate is one decision**, `SessionAdmission.decide(isTracked:agentProgramRunning:)`. It blocks only the discovery of new cards: an entry for a tracked session is `refreshTracked`, and its title, activity time and record path are applied whatever the agent programs do. A new entry is `discover` while an agent program is running and `wait` otherwise, so a persisted record alone never builds a card, and the next re-delivery decides again. The fact comes from `PersistedSessionOwner.isAgentProgramRunning()`; each agent's Discovery section states what an agent program is for it.
- **`SessionManifestSourceOwner`** = lifecycle + reconciliation + `SessionManifestSource`; one or more per agent. **Manifest limit clause**: the manifest is bounded and selected in descending order by the same activity key as the admission window, so every session inside the window is in the manifest. How the bound is applied is each agent's decision and is stated in its Discovery section. A delivery that hits the limit writes a truncation log.
- **`PersistedSessionOwner`** = lifecycle + `AgentObservationSource` + `RolloutSessionLocationSource` + the facts the gate and the eviction need (`isAgentProgramRunning()`, `trackedActivities()`, `stopTracking(_:)`); exactly one per agent. `evictStaleSessions(now:)` is one default implementation over those facts, so no agent writes its own. Eviction is gated by the agent-program-running gate, so nothing stops reading while all agent programs have exited. Its criterion is `SessionAdmission.evicting` on `SessionFreshnessPolicy.windowStale` and real activity, and it covers every tracked state, including a session with manifest membership but no followable record. To evict is to stop the tail and drop the session from tracking; no event reaches the reduction layer. A missing activity value does not stop reading. A deactivated ingress reports an empty tracked set, so the round runs idle and probes nothing.
- **`SessionFreshnessPolicy`** is a pure function and the single source of the freshness axis. The discovery window `windowEligible` and the stop-reading criterion `windowStale` share one window and one inclusive boundary: an activity exactly on the edge is discovered and not stale. The meaning of a missing activity value is passed in by each ingress: admit the session when the agent's own hold is the stronger signal, or skip it and wait for a re-delivery. Each agent's Discovery section states which.
- **Constants** (`AgentMonitorConstants`): `manifestLimit` (24) is the default cap a list source puts on its delivery, and the manifest is the follow-read scope; `recentSessionWindow` is 24 hours (7 days in DEBUG builds). There is no separate follow-read cap, page size or directory mirror cap.
- **Composition consumes the protocol.** An agent lists its resident reads, the manifest TTL rows and its eviction round among them, in its branch of `AgentRegistration.make`, and the shared assembly registers them on the engine, so onboarding an agent adds no registration outside its own branch.
- **The monitoring switch is the data plane's master gate.** The switch in the Agent connections section of Settings enters through one entry, `HookIntegrationStore.onConsentChanged`, into `AgentMonitoringRuntime.applyConsent`. On, the whole plane activates: manifest sources, ingress, evidence, scanner, quota and the IPC extras. Off, it deactivates the same way and synthesizes `ended` to collect the cards. Read-only agents outside the hook consent set use `ProviderDataPlane.readOnlySwitch`. The read layer meets the same gate in two places: `SessionTokenUsageTracker.applyConsent` stops booking first, and a deactivated persisted ingress reports an empty tracked set, so the globally registered eviction rounds run idle while the gate is off. Consumer wiring is independent of consent: it is prepared while off, and a stream flows as soon as the switch turns on.

## Owner Vocabulary (Naming)

The owner column of the star has three classes, by relationship to the physical resource. The repo-wide suffix table is in [naming.md](../../../architecture/naming.md).

| Class | Meaning | Look here to | Examples |
|---|---|---|---|
| `Owner` | Holds the physical resource, single ownership, does IO directly or holds the connection | Add fields or reuse the resource | `…SessionRegistryOwner`, `…GUISessionStoreOwner`, `…ThreadsIndexOwner`, `…GlobalStateOwner` |
| `Source` | A derived publisher: subscribes to others' streams or primitives and publishes a domain stream | Subscribe to a domain stream | `…EvidenceSource`, `…StatusLineQuotaSource` |
| Mechanism word | A primitive shared across agents, with no agent prefix | Compose it; never extend it per agent | `FileTailPool`, `DirectoryEventWatcher`, `AgentReadTickEngine`, `RolloutFileLocator` |

- To reuse a resource, look for the `Owner` and extend its stream; to subscribe to a stream, look for the Domain `Source` port.
- When a resource gains a second consumer, access sinks into a mechanism word and the original owner slims down to "subscribe and publish" under the `Source` suffix.
- Owner capability protocols (lifecycle + reconciliation + stream ports) also end in `Owner`, one per family: manifest, persisted, evidence.

## Resident read ledger

Every resident read has one registration: one row of the Resources table in the agent's chapter. A new resident read is registered first. Cross-agent reads and exemptions are registered below, and an exemption states its reason. On-demand reads (querying the terminal, a jump) are out of scope.

Liveness evidence and jump reverse inference read the list source's snapshot port and touch no disk.

| Read | Driver | Notes |
|---|---|---|
| `AgentReadTickEngine` | Scheduler: wake-up only, no IO | No Domain port, by design |
| `SessionTokenUsageTracker` | No loop of its own: subscribes to the manifest streams and follows line increments | Counts only lines observed while running. Gated by the same `applyConsent` entry: off releases the follows, stops the reads and the accounting; on again resumes from the end without backfill |
| `token-widgets.runtime` | Tick engine, 3s | Run signals for the device's two top slots; not an agent read |

## Drift Contract for Private-Contract Resources

Applies to private-contract data sources: read surfaces the upstream has never promised to keep stable (internal tables, private paths, event names and fields without a contract). Public contracts (official hooks) and append-only fact formats (transcript, rollout) are not covered.

- **Tier each data source** in the agent's chapter (Resources): public commitment, de facto stable, or private contract.
- **Minimize the required set.** Required columns and fields are the minimal semantic set without which a session cannot be recognized or assigned to its layer and round; everything else is optional. The criterion is semantic necessity, not "the read code uses it".
- **Deliver degraded when an optional field is missing.** Assemble the read from the fields that exist and leave the missing ones empty; write a one-time log and keep reading.
- **Stop reading explicitly.** Stop reading and terminate the manifest stream only when the required set or the whole table is missing, and log it. No silently reading dirty data, and no silently swallowing.
- **Declare a version matrix** at onboarding: the verified host versions, at least two, and the local version must be in it.

Two agents met the same drift. One changed the event envelope of its session file, and a parser that recognized only the old envelope lost the prompt and the reply ([Codex](agents/codex.md#record-reading)); the other lacked a column in its session table, and a manifest source that required every column stopped reading ([OpenCode](agents/opencode.md#discovery)). One is a file and the other a table, and the problem is the same: an upstream upgrade changed a private format.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/agent-matrix]]
- Implemented by: `Sources/SlashVibeDomain/Host/AgentMonitoring/ReadLayer/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/`
