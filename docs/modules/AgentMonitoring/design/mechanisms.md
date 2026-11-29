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

# Part A5 Common implementation mechanisms (provider-agnostic, reuse, do not rewrite)

## A5 Common implementation mechanisms (shared engineering techniques, reuse, do not rewrite)

### File read abstraction (two layers)

> Scanning / reading persisted files is not exclusive to ingress; the future memory layer and history backtracking
> will also consume the same "enumerate → locate → parse → streaming read". It is built as a **two-layer abstraction** so that each consumer does not write its own:

- **Layer 1: pure file primitives (provider-agnostic; after the [unified read layer](read-layer.md) = `FileTailPool` +
  `RolloutFileLocator`; placed at the root of `ReadLayer/`, at the same level as `TailedFile`)**
  - Directory enumeration paging is not in this layer -- manifest snapshots are delivered by each owner source ([unified read layer](read-layer.md)).
  - Reverse location: scan **backwards from the end of the file to the last `task_started`/`turn_context` line**
    and return the starting offset of that line -- abort correctness (the current turn's turnKey) and the "read only the latest turn" optimization share
    this one primitive (`RolloutFileLocator.lastMatchingLineStart`).
  - stat-first incremental reads, line buffering, truncation reset. All in-memory state + no persistence; no atime writes.
- **Layer 2: provider-specific adapters** (Codex `CodexRolloutIngress`/`Parser`,
  Claude `ClaudeTranscriptParser`/`Ingress`) -- consume the layer-1 primitives and the manifest stream;
  placed per provider under `ReadLayer/{Claude,Codex}/` (owner source + parsing + ingress + disk evidence).
- **Boundary**: layer 1 does not recognize the `rollout-` prefix, does not parse JSON and does not know the provider; layer 2 does not touch
  directory enumeration / offsets / line buffering. **No third layer is introduced** (turnKey state and questionCallIDs
  are orchestration semantics and stay in their respective consumers).

### Disk write amplification control

> Constraint source: APFS has strict atime -- **reading a file updates atime, which produces a metadata write**
> (confirmed by measurement). The goal is **zero self-writes + reads happen only when a change is known**.

- **stat-first**: each poll round first compares `(mtime, size)` with `stat`, and with no change it **does not read**;
  only with a change does it `readDataToEndOfFile`.
- **Bounded manifest**: discovery goes through each owner's manifest source (FSEvents + TTL, manifest top-24, see
  [unified read layer](read-layer.md)), the full set on disk does not enter the process; there is no resident recursion over a directory tree.
- **Process detection consolidated once**: Codex running detection goes through a shared memo (`CodexReachabilityDetector`,
  1s TTL), and the ingress's agent-program running gate and the liveness evidence share **one**
  `lsof` in the same probe round (limited to the relevant PIDs); GUI mode does not run lsof (running or not is decided by whether the application process exists).

### Startup, pause and exit mechanism

> Exit writes nothing to disk; the only semantics is the "clean stop".

- **Lifecycle order is a cross-layer invariant**: startup / resume first prepare the downstream consumers and the Coordinator,
  then start the upstream producers; pause / exit run in reverse, first stopping the producers and waiting for their current tasks to exit,
  then pausing or terminating the downstream. The Coordinator must not be made to reject first and rollout / transcript stopped afterwards, otherwise
  Infrastructure's tracked / offset has advanced while the Registry has not booked it, and after resume a
  descriptor or JumpAnchor is permanently missing.
- **A recoverable pause does not lose observations**: gating deactivation (`MonitoringLifecycle.deactivate`,
  the runtime orchestration entry is `AgentMonitoringRuntime.suspend()`) only stops new active
  history expansion; the coordinator and the long-lived source consumers stay alive, and batches already yielded / buffered continue to
  be reduced into the Registry. On resume the same source iterator and Registry are reused.
- **exit = orderly shutdown → stop and finish sources → drain consumers →
  `reply(toApplicationShouldTerminate: true)`**. No checkpoint writes to disk, no periodic flush.
- `AgentMonitorCoordinator.shutdown()`: first rejects new attach / expansion requests; after the upstream source stream
  has finished, it does not cancel `sourceTasks` but waits for the iterator to naturally finish reading the buffered batches, then enters
  terminal and ends the snapshot / writeback streams.
- Assembly order: `ingress.shutdown() / transport.shutdown()` (infrastructure stops first, producing no new batches)
  → source stream `finish()` → Coordinator drain / shutdown → `NSApp.reply(...)`.
  Duplicate-start protection keeps a single instance through `AppSingletonGate.prepareForLaunch`: when `app-runtime.lock` cannot be acquired, the already running instance is activated and this launch creates no runtime.
- **No general reconciler is introduced**: the evidence source + the shared scanner are the producer of `SessionLivenessEvent`;
  the reducer's general semantics (process identity binding, wrap-up on validity expiry) are kept.

### Liveness evidence source protocol (determination reduction)

Liveness determination has two halves: **evidence production** (varies by provider: process / registry / GUI list) and
the **determination rules** (shared: the merge pure function `ProbeMerge` is called by the evidence source at its exit; validity bookkeeping, wrap-up, revival and zombie-turn death determination are in the shared consumer layer). Determination
rules must not be reimplemented per provider — drift shows up as zombie cards / cold-start flashes / READY frozen —
so they are reduced by an abstract criterion into a protocol: `SessionLivenessEvidenceSource` (Domain) only answers "what is the merged determination
of this session for this probe", the shared `SessionLivenessScanner` (Application, only stamps the probe time on delivery) + `LivenessReducer` (probe entry: binding guard and validity bookkeeping and wrap-up are in
`PresenceReducer`, and binding facts are forwarded to the content-axis zombie-turn check `ZombieTurnReducer`) --
a new provider does not rewrite the determination.

- **Shape-encoded invariant**: evidence is bounded per session (`SessionLivenessEvidence` is keyed by
  `SessionID`, with the payload = the merged determination `MergedLiveness`)
  -- a global broadcast of "any process starts → all sessions alive" is structurally inexpressible.
- **Omission = silence**: a session the evidence source omits gets no update this round
  (neither admitted nor evicted) -- the minimal unit of narrowed semantics for a single channel weakening (registry unavailable, list shape changed).
- **Whole source unavailable = whole round silent**: when the evidence source throws `LivenessEvidenceSourceError
  .sourceUnavailable`, the shared layer broadcasts nothing for the whole round.

**Probe merging (three-valued channel vocabulary)**: multi-channel evidence is merged at the evidence source's exit by `ProbeMerge`
(a Domain pure function) -- each session gets exactly one `MergedLiveness` per probe, and the scanner and
reducer never face multi-source disagreement. The channel vocabulary is three-valued (`ProbeResult`): `held(
AgentProcessIdentity, reliability)` = I looked and it is held (identity = pid + launchTime + kind;
kind and reliability are declared by each channel and not derived from each other); `absent(reliability)` = I looked
and there is none; `silent` = this probe did not cover it (explicit self-report, not expressed by omission within a batch). Merge rules:

- Any held → alive: the bound identity = the first held in channel order, and reliability follows the bound channel;
  the channel order = the dual-holding preference declared by the provider profile (the Claude registry hold comes first -- binding
  the agent process that executes that turn makes the zombie-turn check more accurate; Codex GUI comes first -- opening the GUI means everything is present, and the CLI hold
  does not fight with it).
- Fully covered (none of the relevant channels in this probe is silent) and all absent → absent: reliability takes the most conservative
  (the longest holding window).
- With a silent and no held → frozen: produces an explicit `.frozen` evidence entry (the lifecycle layer
  books by freeze semantics: does not decide death, and consecutive overruns count as absence, [A2.2](perception.md#a22-end-and-presence-contact-reliability-declared-by-the-evidence-source)). Omission within a batch = the session is not in this
  source's coverage domain. The narrowed semantics of a single-channel weakening are thereby unified -- when the Claude registry is unavailable,
  the CLI channel self-reports silent on each probe, GUI-held sessions still produce evidence as usual, and the rest are frozen.

The merged determination is directly the evidence payload: `SessionLivenessEvidence.liveness: MergedLiveness`,
the scanner stamps `checkedAt` and delivers it unchanged (`SessionLivenessEvent` has the same payload), and the alive determination
has no second vocabulary. Death determination is decoupled from the binding host -- the agent process recorded on a turn is taken from the hook frame ancestor chain
(`Turn.executor`), CLI and GUI are isomorphic, and cross-holding scenarios (GUI binding + CLI execution) are structurally
correct; a future third channel (such as a kernel liveness emitter heartbeat, authoritative ∧
rebind on pid change) is expressed in the channel declaration and needs no new vocabulary.

### Parameters

- Active scan cadence: **determine the visible session set about every 3 seconds** (GUI application process existence / CLI probe);
  probe validity = (tolerated absences + 1) × probe interval ([A2.2](perception.md#a22-end-and-presence-contact-reliability-declared-by-the-evidence-source)).
- Activity validity window: **5 minutes** (`AgentMonitorConstants.activityWindow`) --
  the presence window after a real-time activity event, so a probe gap does not cause a flicker ([A2.2](perception.md#a22-end-and-presence-contact-reliability-declared-by-the-evidence-source)).
- **Keep the idle state** (an unarchived session while the GUI is open / the CLI parked window = open and waiting for input).
- The boundedness of the session list is provided by the manifest limit (`manifestLimit=24` / provider, see
  [unified admission and lifecycle](read-layer.md#unified-admission-and-lifecycle)).
- Scan window: **the latest 24h** (`AgentMonitorConstants.recentSessionWindow` -- the ingress
  discovery window and the reduction layer's freshness share one source, see [A1](perception.md#a1-first-principle-the-visible-session-set);
  Debug internal testing relaxes it to 7 days). For the details of stopping reads on over-age (all tracked states, activity value convention, a missing value does not stop reading)
  see [unified admission and lifecycle](read-layer.md#unified-admission-and-lifecycle).

### Persistence: disk is the source of truth

- Restart = the manifest source re-delivers + tail-reading from the end of the file, with no replay of history; the persisted file itself is
  the source of truth, and exit writes nothing to disk.

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeDomain/AgentMonitoring/Liveness/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Liveness/`
- Implemented by: `Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/`
