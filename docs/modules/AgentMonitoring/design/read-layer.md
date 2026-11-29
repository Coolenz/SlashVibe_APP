---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: AgentMonitoring
tags:
  - agent-monitor
  - domain
---

# Part A6 Unified Read Layer (Star-Shaped Reads)

## A6 Unified Read Layer (Star-Shaped Reads)

> Physical reads converge into a star: a physical resource has one owner, and a new consumer only subscribes to a
> shared stream — it opens no loop, and spawns no subprocess. This section is the authoritative text.

### Star Structure

Physical reads are organized as a four-column star: **physical resource → owner (11) → shared stream (4 port families) → consumer (11)**.
A physical resource has exactly one owner (an Infrastructure component), and the owner publishes read results through the shared-stream
ports; business features all subscribe to streams with zero direct IO; the business layer (`AgentObservationSource` /
reducer / Presence / island card) is unchanged. Without this convergence, each new consumer would add its own watchers, resident loops
and subprocesses over the same resources.

Four design disciplines:

1. **Single ownership**: a physical resource has exactly one owner; a second feature that wants to read it can only subscribe to the stream.
2. **Shallowest common layer**: a shared stream carries only the shallowest layer that all businesses need in common (identity, name, time,
   path, line, probe evidence, raw connection push text); business parse results are derived by consumers from the stream and do not enter the shared stream.
3. **The engine and the business do not know each other**: the engine knows only "read closure + cadence"; an owner knows only its own
   resource and stream ports; a consumer knows only stream ports.
4. **Read the native form, do not build your own**: the provider's native indexes (session_index, threads table, GUI store,
   registry) are the only source of truth, and SlashVibe builds no index or read state of its own.

### Four Kinds of Shared Streams (Port Families)

"Four kinds of streams" is a classification of port families, not exactly four protocols; one owner can conform to multiple
  ports at once — this is where "one physical read, many derivations" lands (the app-server connection handles only quota;
  the Claude GUI store source = manifest + viewed signal; the Codex global state source = viewed signal — both
  implementations of the viewed-signal stream are driven by file-state diffing and always deliver one-shot events, and `SessionViewedSource`
  does not belong exclusively to the connection family; see "Viewed signal" below).

| Stream | Deliverable | Port |
|---|---|---|
| Manifest snapshot stream | Session entries (identity / name / latest activity / path / archived) | `ReadLayer/SessionManifestSource` (`SessionManifestEntry` is idempotent, last-writer-wins, and produces no deletion marker (tombstone)) |
| Line increment stream | Complete new lines appended to an append-only file | `ReadLayer/FileTailSource` (tail pool = [A5 layer-one primitive](mechanisms.md#file-read-abstraction-two-layers) pooled, no third layer is built; subscribe by path + start offset) |
| Probe result stream | Session liveness evidence | `Liveness/SessionLivenessEvidenceSource` (carries only stream pushes; there is no pull entry) |
| Connection RPC/broadcast stream | Resident-connection pushes / broadcasts / request-responses | `AgentQuotaSource`, the `CodexIPC*Port` family |

- **The driving mode decides only "when to read"; the stream shape decides "what is delivered"**: FSEvents is only a trigger
  (it carries no data); after receiving an event the owner re-reads the file and delivers that session's latest complete entry; status-point
  data (index rows, registry JSON, GUI store JSON) delivers entry snapshots, and append-only logs
  (rollout / transcript) deliver line increments; cold-start batches, TTL reconciliation, and wrap-up of entries for exited processes
  are all digested by the owner — polling sources and event sources are isomorphic to the consumer.
- **Viewed signal**: the Domain
  carries only the one-shot signal "the session has been viewed" (`SessionViewedEvent`:
  sessionID / viewedAt) and does not synthesize `hasUnread`; the signal source is the Infrastructure adapter
  `SessionViewedSource`. Codex = the GUI
  global state file `~/.codex/.codex-global-state.json`'s
  `electron-thread-read-state-v1.unreadByIdentity` (the persisted truth of the GUI unread dot;
  `CodexGlobalStateOwner` diffs "unread dot goes from present to absent" into an event; driven by FSEvents + engine 10s TTL,
  stat-first, the first read builds a baseline silently; the IPC following broadcast is not used — its semantics are misaligned, see
  [§External fact conclusions](#external-fact-conclusions)); Claude = a change to the GUI store's `lastFocusedAt`
  (this field = the session interaction stamp, written only on navigation entry — pure activation and
  blank clicks write nothing, and viewed = any change is isomorphic with the GUI; see
  [§External fact conclusions](#external-fact-conclusions)).

  **Pipeline**: two Infrastructure sources → Application `SessionViewedFanout` (a stateless
  outlet: fan-in the two providers' viewed events → fan-out to all consumers; conforms to
  `MonitoringLifecycle`, with a resident subscription that is not canceled with the gate — a source's single stream is a one-shot subscription surface) →
  two kinds of consumers:
  - **Device link (product line)**: CDC viewed command word `0x26` best-effort downlink (draft
    see [SV-cdc-display-downlink.md](../../EmbeddedSystemIntegration/links/SV-cdc-display-downlink.md), to be enabled once the firmware side implements it). The device manages
    unread itself (establish = done within the snapshot, clear = its own jump or the `0x26` signal), clears on receipt,
    and idempotently ignores unknown sessions; rebuilding viewed state after a device restart is the device's own business. The host app
    only fills in the scenario of "the user bypasses the device and reads directly in the agent GUI" — **the unread signal is never
    sent to the device** (only the single viewed signal is sent best-effort; unread state itself is not sent in either direction).
  - **Island debug synthesis (debug line)**: `IslandUnreadTracker` (SlashVibeApp,
    the device stand-in) — consumes the same outlet stream with the same semantics (clear on receipt), and with no device
    simulates the "completion lights up × viewed clears" effect. Four inputs: completion notification (establish; the discovered
    candidate discovery layer suppresses with the same criterion), outlet viewed event (clear), monitoring snapshot (revoke — an unread dot
    must not outlive its card), Island jump success (local immediate viewed, simulating the device's jump
    self-read; the GUI navigation echo event triggered by the jump arrives late, and the double clear is idempotent).

  **Best-effort contract**: the signal is not cached, not replayed, and loss on disconnect is not compensated — consequence of loss =
  unread stays lit until the next signal or the session's own interaction (jump / next navigation) self-heals it, which is acceptable;
  a turn completing within the second-level in-flight window may be cleared by a late viewed signal (low probability, light consequence), accepted.
  Establishing consults no viewed-state derivation (a three-state gate on viewed evidence would miss "completed after walking away",
  since Claude has no blur signal).

  **Known gap (isomorphic with the device, not a bug)**: local CLI sessions have no viewed-signal source — unread
  can only be cleared by jump (CLI threads are not tracked in the GUI unread list); Claude
  GUI dwell reading produces no event (`lastFocusedAt` is written only on navigation entry — clicking the already selected row
  is also dwell reading and writes nothing), and the lit state persists until the user's
  next navigation or jump. Codex GUI view toggling is fully covered by the global state file (viewing removes it from
  the list, with no dwell-reading gap; the file has no view-time field, and `viewedAt` takes the observation time).

### Title Rules (Live Value, Refreshed with the Manifest Stream)

Title = the current session name held by the provider, delivered with the manifest entry and refreshed continuously: a value after the user renames manually
arrives through an FSEvents / TTL re-delivery, ingress lands the title change as a descriptor
observation, and the reducer merges it into the already-built session by last-writer-wins; taking the first value only at card creation is a contract violation.
The agent-program-running gate only blocks newly discovered card creation, not entry updates of already-tracked sessions (title / activity time /
record path) — if the gate blocked updates, a rename that had not arrived before the agent program exited would be lost permanently. Contract surface:
the `SessionManifestEntry` semantic convention and `PersistedSessionOwner` (Domain).

Title mapping per source:

| provider | Title source | Rename propagation |
|---|---|---|
| Codex | threads `name` (user rename) ?? `title` (auto-generated) | A rename writes name → picked up by the next manifest re-delivery |
| Claude Desktop | `title` in the GUI store's `local_*.json` (`titleSource: auto/custom`, present from the first turn) | A desktop rename writes the store file → FSEvents |
| Claude CLI | `name` in the registry's `<pid>.json` (written by the CLI engine, same value as the desktop store) | An engine rename writes the registry → FSEvents |

The transcript's `ai-title` / `custom-title` lines are demoted to supplementary signals: when the manifest source cannot give a
title, tail lines serve as the fallback (the window in which a CLI session's registry has no name yet); they do not carry the main channel.
When the title is empty, the presentation layer falls back to showing the last segment of the working directory name.

### Discovery Responsibility Split (by Session Entry Point)

| Entry point | Codex | Claude |
|---|---|---|
| GUI main session (runtime) | threads table FSEvents + TTL (threads index source; `session_index.jsonl` is written only on the GUI path and lags in timing — see below, the read layer does not use it) | GUI store `local_*.json` FSEvents (GUI store source) |
| CLI (runtime) | threads table FSEvents + TTL (same source; a CLI session's row lands ~1s after the turn starts, measured) | `~/.claude/sessions/<pid>.json` registry FSEvents + TTL (registry source) |
| Sub-agent / Guardian review thread | In-row filter in threads SQL (`thread_source ∈ {subagent, guardian_review}`, not delivered on the source side — every sub-agent's first row carries a parent id; Guardian was labeled `subagent` before Codex 0.160 and from 0.160 is the separate value `guardian_review`) | Follows the main session's transcript |
| Cold start / history paging | threads SQL (paged by activity time descending: id→rollout_path→name→archived→updated_at) | GUI store (including archived). CLI history is not provided (zero tree enumeration — a dead CLI session has no native-form index, the projects tree paged on demand is not built, and it will be designed when there is a real demand) |

The threads table fully covers all sessions (GUI, CLI and sub-agent; `rollout_path` tracks compaction renames).
`session_index.jsonl` is written **only on the GUI path** — a thread created through an independent
app-server connection (thread/start + a complete turn) has zero appends; its appends also come ~9s after session creation and
**~3s before threads.name is persisted**, so using the index as the name-change signal would read the old value. Conclusion: **discovery and the name-change signal are all
carried by the threads index source's direct read** (a single source, isomorphic with the Claude GUI store source; the index never covers CLI /
independent connections, the threads coverage is strictly broader, and the read layer has zero dependence on the index — if Codex later stops writing or rewrites the
index, nothing is affected).
Session origin is judged by `originator` × `source`: `originator` distinguishes the host (`Codex Desktop` /
`codex-tui` / `codex_exec` / client names such as `slashvibe-probe` — the app-server
connection's clientInfo.name), and `source=vscode` is the execution-surface marker for threads created through app-server
(the desktop GUI and an independent app-server connection carry the same marker).
Known latency characteristic: a thread held by the GUI may be persisted late (observed: an INSERT 10 minutes
after activity and a DELETE 1s later) — WAL visibility lag, which TTL reconciliation can backstop.

### Unified Tick Engine and Read Scope

- **Unified tick engine** (Infrastructure, no Domain port, registered at Composition assembly):
  registers "read closure + cadence + phase", staggered within the same tick to avoid an IO storm; FSEvents event sources sit outside the engine and
  feed into the same set of stream ports. The engine does not parse data, does not know sessions, and holds no business truth.
- **No resident directory-tree scanning**: runtime discovery = threads table FSEvents + TTL (GUI and CLI
  share the same source — neither index append nor hook push is relied on); cold start and
  history paging = threads SQL paging. The read layer does not enumerate the `~/.codex/sessions` tree,
  does not re-read the rollout first line `session_meta`, and does not read titles directly from `state_*.sqlite`
  (title comes from the threads row); `RolloutFileLocator` is a shared primitive for reverse location.
- **Tokens count only lines observed while the app runs**: tokens are purely tail-derived.
  The consumer = `SessionTokenUsageTracker` (the second consumer of the Infrastructure
  read layer): it subscribes to the three manifest streams + two tail pools, and follow-reads always use
  `FileTailSource.joinAtEnd` (from the current end, no history replay, zero catch-up reads at attach);
  Claude = assistant-line usage increments added directly, Codex = `token_count` cumulative differencing
  (the first sighting counts 0 as the baseline). Booking time is the booking month: each batch of increments is atomically accumulated into a "month × provider"
  row (`token_monthly_usage`, 24 rows for a year), and after a write an updates pulse is sent to drive
  `HomeStatsCoordinator` to re-read. Semantics of the basis = "usage observed while SlashVibe is running":
  offline periods are not counted and not backfilled afterward; while the provider monitoring switch (consent) is off the basis is the same
  (follow-read released, manifest entries not admitted, resuming from the end when re-enabled); known gaps = a few lines in the follow-read gap and the
  compaction-rename re-subscription gap, and the double counting of Claude in-place truncation replay (should not happen under append-only
  semantics).
  Session-level state is reduced to subscription management and the Codex baseline — no admission window (zero IO when joining at the end, and the tracked set
  is bounded by the manifest limit), no cumulative ledger, and no replay-idempotency burden.
  Tail pool subscription semantics: each subscriber gets the start point it requested — a lagging cursor =
  a one-time chunked catch-up read (memory bounded), an ahead cursor = delivered once passed, and the `joinAtEnd` sentinel = from the
  current end; catch-up reads / gating are load-bearing semantics for ingress's own races (after the tracker joins at the end, the interleaving of ingress attaching
  `replayStartOffset` later still happens), while the physical read is still shared and done once.

### Unified Admission and Lifecycle

The time criterion is unified across the whole chain on "real turn activity", and admission and lifecycle move into the Domain protocol surface
(rendering policy does not enter the protocol — how many to show and how to order belong to the presentation layer):

- **`MonitoringLifecycle`** (three phases, a single definition across the repo): activate (activate/resume, idempotent,
  re-attach without rebuild) / deactivate (gate pause: stop all IO drivers, keep in-memory state and outward streams) /
  shutdown (process-level termination: release resources, finish streams, irreversible). The orchestration layer's generation
  numbering identifies and discards stale deactivation requests.
- **Three-phase vocabulary is uniform across the whole stack**: the IPC lane
  (route/approval ingress, viewed source, subscriber/reply client), quota
  (two sources + coordinator + app-server client), `HookTransport`, the evidence sources,
  the tick engine, `DirectoryEventWatcher`, the bridge ingress, and the writeback coordinator all follow it.
  Two-phase exceptions are kept honest: `SessionLivenessScanner` and the Island overlay have only
  activate/deactivate (no independent termination phase; stream termination drives the exit); the App-layer debug part
  `IslandUnreadTracker` is likewise two-phase (no process-level resources). `SessionViewedFanout`
  has all three phases, with deactivate an empty implementation — the viewed sources stop producing by themselves during the gate period, and the outlet's subscription is resident
  (a source's single stream is one-shot, and cancellation cannot be re-attached).
  `AgentMonitoringRuntime`'s own start()/suspend()/shutdown() are the orchestration entry points of the login gate
  and do not belong to the component phase vocabulary.
- **`ManifestReconciliation`**: reconcile() = idempotent TTL re-delivery. Dual mission: FSEvents lost-event self-healing;
  a carrier for gate re-evaluation of tools opened later.
- **`SessionManifestSourceOwner`** = Lifecycle + ManifestReconciliation + SessionManifestSource:
  Discovery owner (1..N per provider). **Manifest limit clause**: the manifest must be bounded and selected in descending order by the same
  activity key as the admission window (all qualified ones in the window are in the manifest); the bounding mechanism is free per provider; when delivery hits the limit,
  a truncation log is written (Codex threads SQL top-N, Claude registry = a structural bound of live processes,
  Claude GUI store = top-N before delivery).
- **`PersistedSessionOwner`** = Lifecycle + AgentObservationSource +
  RolloutSessionLocationSource + evictStaleSessions(now:): discovery + observation owner (exactly one per
  provider). Evict contract: gated by the agent-program-running gate (reading is not stopped when all agent programs have exited); criterion =
  `SessionFreshnessPolicy.windowStale` (real activity), **covering all tracked states** —
  including untracked-record tracking (sessions with manifest membership but no followable record); evict = stop the tail, remove from
  tracking, and send no event to the reduction layer; a missing activity value does not stop reading.
- **`SessionFreshnessPolicy`** (a pure function, the single source of the freshness axis): the 24h window criterion is single-sourced on both sides —
  the discovery window `windowEligible` and the stop-reading `windowStale` are complementary, sharing the same window and boundary inclusion (an activity on the window edge is
  discovered and not stale, switching seamlessly); the semantics of no activity value are passed by ingress per source (Claude
  registry = .admit holding a strong signal, Codex = .skip).
- **Convergence constants** (`AgentMonitorConstants`): `manifestLimit=24`
  (per provider, manifest = display-semantics top-24 = follow-read scope); `recentSessionWindow=24h`.
  A follow-read cap, paging page size, and directory mirror cap do not exist — boundedness is provided by the manifest limit alone.
- **Runtime/Composition consume the protocol**: the engine registration of manifest source TTL and ingress eviction goes through the protocol
  array — onboarding a new provider = appending one entry, with no new registration block.
- **The monitoring switch = the provider data plane master gate (a single convergence point)**: the Settings Software section
  switch (consent, string surface `"claude"`/`"codex"`) enters through the single entry
  `HookIntegrationStore.onConsentChanged` into
  `AgentMonitoringRuntime.applyConsent` — on = the whole bundle activates (manifest source, ingress,
  evidence, scanner, quota, and IPC extras), off = mirrored deactivation + synthesized ended
  collecting the cards. The read layer converges at the same gate in two places: `SessionTokenUsageTracker.applyConsent`
  stops booking first through the same entry (releasing that provider's follow-read = tail pool subscription count back to zero stops reading; manifest entries
  are not admitted, and re-enabling resumes from the end without backfill); both ingress `evictStaleSessions`
  hold activate/deactivate lifecycle guards (the engine rounds of eviction are registered globally by the engine, and run idle while the gate is deactivated,
  so no probing happens). Consumer wiring (attach) is independent of consent —
  it is prepared in the off state too, and a stream flows as soon as it is turned on.
- **Conformance anchors**: `IngressLifecycleConformanceTests` (pause keeps state / resume
  does not rebuild / termination no-op), `CodexRolloutIngressDiscoveryTests` (boundary line renewal /
  load marker does not renew), `ClaudeGUISessionStoreOwnerTests.manifestCappedToNewestByActivity`
  (the manifest takes the newest by activity time), T12 scenario 4 (completion at the discovery layer does not pop a notification).

### Owner Vocabulary (Naming)

The middle column of the star is divided into three classes by "relationship to the physical resource", each with one suffix (the repo-wide naming formula and the general
suffix table are in [architecture/naming.md](../../../architecture/naming.md)):

| Suffix | Meaning | Criterion | Examples |
|---|---|---|---|
| `Owner` (implementation) | Holds the physical resource, single ownership, does IO directly or holds the connection | To add fields / reuse the resource, look here | `ClaudeSessionRegistryOwner`, `ClaudeGUISessionStoreOwner`, `CodexThreadsIndexOwner`, `CodexGlobalStateOwner` |
| `Source` (implementation) | Derived publisher: subscribes to others' streams / primitives, then publishes a domain stream | Does not touch the physical resource itself | `ClaudeEvidenceSource`, `CodexEvidenceSource`, `ClaudeStatusLineQuotaSource` |
| Mechanism word | General base: a primitive shared across providers | No provider prefix, can be composed by multiple owners | `FileTailPool`, `DirectoryEventWatcher`, `AgentReadTickEngine`, `RolloutFileLocator`, `ClaudeProcessDetector` |

- **Reuse entry**: to reuse a resource, look for the `Owner` (extend the stream); to subscribe to a stream, look for the Domain `Source` port.
- **Evolution path**: when a resource gets a second consumer, access sinks into a general primitive (the tail pool is this form),
  and the original owner slims down to "subscribe + publish", changing to the `Source` suffix.
- Base mechanism words already express shared ownership themselves — "pool" means one pool for many uses, memo means a single execution;
  the `Owner` suffix is reserved for resource holders.
- Owner capability-surface protocols (a combination of lifecycle + reconciliation + stream ports) likewise end in `...Owner`,
  one per family: manifest family / persisted family / evidence family.

### Drift Contract for Private-Contract Resources

Applies to: private-contract data sources — read surfaces the upstream has never promised to keep stable (internal tables, private
paths, event names / fields without a contract). Public contracts (official hooks) and append-only fact formats
(transcript / rollout) are not covered by this section.

- **Contract tiers go into the resource table**: each data source is annotated with a stability tier (public commitment / de facto stable / private
  contract); private-contract resources are designed per this section.
- **Minimize the required set**: required columns / fields = the minimal semantic set without which a session cannot be recognized or correctly assigned to a layer / round,
  and everything else is optional. The criterion is semantic necessity, not "the read code uses it".
- **Degraded delivery when optional ones are missing**: assemble the read from the fields that actually exist, with missing fields left empty; a missing optional field writes a
  one-time log (no spamming within a reconciliation period) and does not stop reading.
- **Stop reading explicitly**: stop reading and terminate the manifest stream only when the required set is missing or the whole table is missing; stopping must
  write an explicit log — no silently reading dirty data, and no silently swallowing.
- **Version matrix**: at onboarding, declare the verified host versions (at least two), and the local version must be in the matrix;
  when the sampled version and the local version differ, check the read layer's behavior on that version difference by difference.

Evidence (providers.md acceptance table rows C9, C12): Codex's rollout files changed their
event envelope with the CLI version, and a parser recognizing only the old envelope loses the prompt and reply under the new CLI; OpenCode's
`session_v2` table has no `time_busy` column on 2.0.x, and a manifest source with all columns required stops reading. The data
sources of the two pitfalls are a file and a table respectively, but the problem is the same — an upstream upgrade changing a private format — so the
clause is not tied to a data source type.

### External Fact Conclusions

- **Codex viewed signal**: the IPC following broadcast semantics are misaligned (it reflects only stream-subscriber membership changes,
  with zero frames when switching between already-open sessions); viewing truth = `~/.codex/.codex-global-state.json`'s
  `electron-thread-read-state-v1.unreadByIdentity` diffing "unread dot goes from present to absent"; the IPC broadcast
  bus is retired along with zero consumers (the writeback channel is unaffected).
- **Claude viewed signal**: there is no natively readable unread bit; `lastFocusedAt` is written only on navigation entry,
  and clicking the already selected row (dwell reading) writes nothing — "dwell reading produces no event" is the upper bound of GUI write semantics,
  with no room to switch sources.
- **Official read-state broadcast** (`thread-read-state-changed`) is gated off by StatsIG gray release;
  once opened it can be upgraded to a direct read (a future option, not depended on now).
- **threads table FSEvents silent coalescing**: continuous WAL writes during a turn produce zero deliveries, and delivery is coalesced about
  ~2s after the last write; fallback = `codex.threads.ttl` 3s, with new-session first-card discovery latency ≤3s.
- **The Claude registry socket (`notify_idle`) is unusable**: a subscriber must hold a real session inbox verifiable by the registry,
  and an external observer cannot pass verification — the registry source stays with FSEvents + TTL; the entry's
  `status` field (idle/busy) is persisted at ms level on turn boundaries and is a native per-turn signal usable in the future
  (just extend the reader fields).
- **The codex CLI install location candidate list is unified**: `CodexCLILocator` is the single definition, shared by the trust gate
  and the quota app-server startup (including the new layout of `codex-cli/` in the 0.158.x desktop package).

The ledger is maintained with [providers.md](../providers.md) (the provider onboarding profile): each provider profile row = resource / supporting feature / onboarding port / driver;
cross-provider shared reads and exemptions are in the ledger section; any new resident read must first be registered in the corresponding profile,
and an exemption must state its reason.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/providers]]
- Implemented by: `Sources/SlashVibeDomain/AgentMonitoring/ReadLayer/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/`
