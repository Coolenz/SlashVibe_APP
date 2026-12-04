# Shared implementation mechanisms

Engineering means and numeric constants that every agent reuses. An agent does not rewrite them.

## File read abstraction (two layers)

Reading an append-only session file is built as two layers, so that each consumer writes none of its own. An agent whose session record is such a file uses both layers; each agent's chapter says whether it does.

- **Layer 1, pure file primitives** (agent-agnostic, at the root of `ReadLayer/`): `FileTailPool` for incremental reads and `RolloutFileLocator` for reverse location.
  - Reverse location scans backwards from the end of the file to the last line that starts a turn and returns that line's starting offset (`RolloutFileLocator.lastMatchingLineStart`). The caller supplies the predicate that recognizes such a line. Abort correctness (the current turn's key) and "replay only the latest turn" share this one primitive.
  - An incremental read compares the file size with the tracked offset and reads only what is new; it buffers incomplete lines and resets on truncation. All state is in memory.
- **Layer 2, the agent's own reader** (under `ReadLayer/<Agent>/`): its parser and its ingress. They consume the layer-1 primitives and the manifest stream.
- **Boundary**: layer 1 recognizes no file-name prefix, parses no JSON and knows no agent. An agent's native index is not layered: its owner reads the on-disk format directly, as the [unified read layer](read-layer.md) requires.

## Disk write amplification control

APFS has strict atime: reading a file updates atime, which is a metadata write. The goal is that SlashVibe writes no data of its own and reads file data only when a file has grown.

- **Read only what grew**: the tail pool reads file data only when the size has passed the tracked offset.
- **Bounded delivery**: each owner bounds what it delivers on the side that reads (the manifest limit clause in the [unified read layer](read-layer.md#unified-admission-and-lifecycle)), so the full on-disk set never enters the process.
- **One process probe per round**: when several consumers need the same process fact, the fact is read once per round through a short-lived memo, so the admission gate and the liveness evidence never probe the same process twice.

## Hook installation

- **The event list is data.** `HookConfigInstaller` holds each agent's managed events as `[ManagedHookEvent]`, and only an event that needs an answer is `blocking`. An observe-only event made blocking stalls the agent on every step.
- **Install and uninstall boundaries.** An installed hook stays; the relay is atomically overwritten from the app bundle each time; sanitize/uninstall matches the `# slashvibe-` marker prefix across all generations (so legacy entries do not linger or double-deliver) and deletes only our own entries. When a third-party tool registers hooks on the same events, decisions combine as any-deny-wins — disable the other tool before reproducing approval or yield behavior. Configuration is written atomically.
- **The relay is replaced, never merged.** `RelayBinaryDeployer` copies the relay from the app bundle at every launch, atomically and always overwriting.
- **One backup per configuration file.** `<config>.slashvibe-backup` is overwritten, not accumulated.
- **A conflict is refused.** A plugin file of the same name that carries no marker makes the installer fail with `pluginFileConflict`; it does not replace a file it did not write.
- **Self-check and patrol.** `startupHealthCheck` installs what is missing for the agents the user consented to. A health patrol runs every 60 seconds and repairs drift. `HookHealthScanStrikes` counts the consecutive unhealthy rounds per agent; at the second, that agent's switch is turned off, once, and the other agents are not affected. An agent whose CLI is not installed is the normal steady state: hooks are installed once its configuration directory appears.

## Startup, pause and exit

Exit writes nothing to disk; the only meaning of exit is a clean stop.

- **Lifecycle order is a cross-layer invariant.** Startup and resume first prepare the downstream consumers and the coordinator, then start the upstream producers. Pause and exit keep the reverse order, which loses no data. The other order does: the reader's offset advances while the registry has not booked the lines, and after a resume a descriptor or a jump anchor is missing for good.
- **A pause keeps the registry.** `AgentMonitoringRuntime.suspend()` runs in this order:
  1. It hides the presentation: the Agent Island and its unread tracker. They only read snapshots, so hiding them first affects no draining.
  2. It stops each agent's plane in reverse order: the producer, then the manifest sources, then the ingress that consumes them.
  3. It stops the tick engine and the hook transport.
  4. It stops the bridge ingress, which releases its write-back routes, and downgrades the pending write-back requests to `.sourceOnly`.

  Batches that a persisted ingress already yielded are still reduced; probe batches and hook frames that arrive during the pause are dropped. Resume reuses the registry and the coordinator's iterators, and the manifest and tail consumers subscribe again.
- **Turning an agent off ends its sessions.** `applyConsent` stops that agent's plane and ends its shown sessions with a source-side end, which drains their routes.
- **Exit order.** `AgentMonitoringRuntime.shutdown()` first suspends. It then finishes every plane, the tick engine and the hook transport, and only then the long-lived consumers: the quota coordinator, the bridge ingress, the monitor coordinator, the viewed outlet and the token tracker.
- **The coordinator drains before it terminates.** `AgentMonitorCoordinator.shutdown()` first rejects new `attach` calls. After the upstream stream finishes it lets the iterators read the buffered batches to the end, then ends the snapshot and write-back streams.
- **One instance per machine.** `AppSingletonGate.prepareForLaunch` acquires `app-runtime.lock`. When it cannot, the already running instance is activated and this launch creates no runtime.

## Liveness evidence source protocol

Liveness has two halves. Evidence production varies by agent (process, registry, GUI list). The determination rules are shared and are not reimplemented per agent: drift shows up as zombie cards, cold-start flashes or a session frozen at READY. The rules are therefore reduced to a protocol.

- `SessionLivenessEvidenceSource` (Domain) answers only "what is the merged verdict of this session for this probe".
- `SessionLivenessScanner` (Application) only stamps the probe time and delivers.
- `LivenessReducer` is the probe entry. The binding guard, the bookkeeping and the wrap-up live in `PresenceReducer`, and the binding fact is forwarded to the content axis's zombie-turn check (`ZombieTurnReducer`).

Three rules carry the narrowing semantics:

- **Bounded per session.** `SessionLivenessEvidence` is keyed by `sessionID` and carries one `MergedLiveness`, so a global broadcast of "any process starts → all sessions alive" cannot be expressed.
- **Omitted means out of scope.** A session the source omits gets no update that round: this source neither admits nor evicts it. Its contacts still decay with the global probe clock.
- **A whole source unavailable means a silent round.** The stream does not throw, and no batch reaches the consumer. `LivenessEvidenceSourceError` names this boundary failure; no adapter reports it today.

**Probe merging.** Each agent merges its channels at its exit with `ProbeMerge`, a Domain pure function, so each session gets exactly one `MergedLiveness` per probe and the scanner and the reducer never see a disagreement between sources. A channel reports one of three values (`ProbeResult`):

- `held(AgentProcessIdentity, reliability)`: I looked and it is held. The identity is pid, launch time and kind; kind and reliability are declared by the channel and do not derive from each other.
- `absent(reliability)`: I looked and it is not held.
- `silent`: this probe did not cover the session.

Merge rules:

- Any channel held → `alive`. The bound identity and the reliability follow the first held channel in the order the agent declares.
- No channel silent and all absent → `absent`, with the most conservative reliability (the longest hold validity).
- Some channel silent and none held → `frozen`. The lifecycle layer books it with freeze semantics (see [End and presence contact](perception.md#end-and-presence-contact)).

The verdict needs no second vocabulary: `SessionLivenessEvidence.liveness` is the `MergedLiveness`, the scanner stamps `checkedAt`, and `SessionLivenessEvent` carries the same payload. Death is judged apart from the bound host: the agent process recorded on a turn comes from the hook frame's ancestor chain (`Turn.executor`), so a session bound by a GUI channel but executed in a terminal is handled correctly.

## Parameters

- **Probe cadence: 3 seconds** (`AgentMonitorConstants.probeInterval`). The visible session set is determined about every 3 seconds. Probe validity is (tolerated absences + 1) × probe interval (see [End and presence contact](perception.md#end-and-presence-contact)).
- **Activity validity: 5 minutes** (`AgentMonitorConstants.activityWindow`): how long a session stays present after a live activity event, so a gap between probes causes no flicker.
- **Keep the idle state**: an unarchived session is present while the GUI is open or a CLI window is parked, even when it only waits for input.
- **Manifest limit**: `AgentMonitorConstants.manifestLimit` (24) is the default cap a list source puts on what it delivers. An agent whose index needs another bound states it in its own chapter (see [unified read layer](read-layer.md#unified-admission-and-lifecycle)).
- **Scan window: the latest 24 hours** (`AgentMonitorConstants.recentSessionWindow`; DEBUG builds relax it to 7 days). The discovery window and the freshness term share this one source (see [Display formula](perception.md#display-formula)). Stopping reads on over-age sessions is in the [unified read layer](read-layer.md#unified-admission-and-lifecycle).

## Persistence: disk is the source of truth

A restart is the manifest source re-delivering and each ingress replaying the latest turn of every discovered session from the file. SlashVibe persists nothing of its own, and exit writes nothing to disk.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/design/process]]
- Implemented by: `Sources/SlashVibeDomain/Host/AgentMonitoring/Liveness/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Liveness/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/`
