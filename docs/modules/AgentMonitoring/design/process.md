# The process: twelve steps and what each agent fills in

Agent Monitor follows one process for every agent. This chapter is that process: twelve steps in four phases. Each step says what the step handles, which part is the same for every agent, and which part the agent supplies. The rules of the shared part live in the other chapters and are linked from each step; the answers of the current agents are in the [agent matrix](../agent-matrix.md).

| Phase | Step | What the step handles |
|---|---|---|
| Facts in | [Hook installation](#hook-installation) | Getting the right to read and to be asked |
| | [Perception](#perception) | Which sessions the user can see |
| | [Discovery](#discovery) | Which sessions to track, and how to get back to them |
| | [Record reading](#record-reading) | Turning stored records into facts |
| | [Live events](#live-events) | Turning hook and plugin frames into facts |
| State | [Reduction](#reduction) | Turning facts into session state |
| | [Judgment](#judgment) | Deciding what is over: a session, a turn, a process |
| Action | [Presentation](#presentation) | What is shown, and when the user is told |
| | [User actions](#user-actions) | Approving, answering and jumping back |
| | [Write-back](#write-back) | Delivering a decision to the agent |
| Runtime | [Side channels](#side-channels) | Quota, token usage and the viewed signal |
| | [Start, pause and exit](#start-pause-and-exit) | Keeping the order that loses no data |

## Facts in

### Hook installation

**Shared part.** SlashVibe changes an agent's configuration only through its installer. The managed events are declared as data (`ManagedHookEvent`), and only an event that needs an answer blocks; every other event is observed without a reply. The installer keeps to its own entries: it recognizes them by the `# slashvibe-` marker prefix across generations, writes atomically, overwrites the relay from the app bundle at every launch and keeps one backup per configuration file. On a conflict with a file it did not write, it refuses instead of replacing it. A self-check at startup installs what is missing, and a health patrol every 60 seconds repairs drift; an agent that is unhealthy two rounds in a row is switched off (`HookHealthScanStrikes`). Details: [Hook installation](mechanisms.md#hook-installation).

**Handed to the agent.**

- Where its configuration lives, and what the marker namespace of its entries is.
- Which events exist, and which of them need an answer.
- How a handler becomes trusted.
- Which socket the relay is called on.

### Perception

**Shared part.** Every 3 seconds each session receives one merged verdict. A session is present when it is not ended and a channel holds it within the probe validity or it was active within the activity validity. The probe validity is (tolerated absences + 1) × 3 seconds: 6 seconds for an authoritative channel, 9 seconds for a best-effort one; the activity validity is 5 minutes. A channel that did not look at a session is silent. When no channel holds the session and one is silent, the verdict is frozen and no death is declared until the freeze lasts the whole window. A record read from disk is never presence evidence. Rules: [Display formula](perception.md#display-formula), [End and presence contact](perception.md#end-and-presence-contact), [Liveness evidence source protocol](mechanisms.md#liveness-evidence-source-protocol). The process facts of a round come from one reachability detector per agent, and every consumer reads that one ([Process probes](mechanisms.md#process-probes)).

**Handed to the agent.**

- The GUI channel: which sessions its desktop app can show, and which of its own files list them.
- The CLI channel: how a session that runs in a terminal is recognized.
- How reliable each channel is, and in which order the channels are merged.
- The identity of the desktop app's host process, which tells a reopened app from the one before.
- Its reachability detector: which process probes it runs, and which facts of a round it states.

### Discovery

**Shared part.** SlashVibe discovers sessions only through the agent's own session index, never by walking directories. The index is bounded, and what it delivers is the follow scope. A session is admitted when the agent program is running and the session passes the discovery condition; the 24-hour window on its activity time comes on top (7 days in DEBUG builds). A discovered session is claimed through `AgentPresenceClaim` and must declare either an exact jump target or that it is held without one. The claim opens a candidate; only perception makes it present. When a session leaves the window, reading stops and no event is sent. Rules: [Unified Admission and Lifecycle](read-layer.md#unified-admission-and-lifecycle), [Discovery Responsibility Split](read-layer.md#discovery-responsibility-split-by-session-entry-point).

**Handed to the agent.**

- Which file or table is the index, which columns it has, and how many entries are delivered.
- The discovery condition: what counts as held, and what counts as listed.
- Where the title and the working directory come from.
- What a missing activity time means: admit, or wait for a later delivery.
- The session surface: GUI, CLI or unknown.
- The jump target, or the reason the session has none.

### Record reading

**Shared part.** One resource has one reader; everything else subscribes to its stream. An append-only file is read only for what has grown, an incomplete line is buffered, and a truncation restarts the read. Reading starts at the last line that starts a turn, so after a restart the latest turn is replayed with its own end state. Each line becomes an observation: a fact with the time it happened on the agent side, seen as a persisted record. Rules: [File read abstraction](mechanisms.md#file-read-abstraction-two-layers), [Observation](reduction.md#observation).

**Handed to the agent.**

- Where the record is.
- Which line starts a turn, which ends it, which marks a failure and which marks an interruption.
- Which lines carry progress, tools, questions, plans and the approval level.
- Which time is activity, and which time only says that the file was opened.

### Live events

**Shared part.** The agent's hook calls the relay, and a frame that needs an answer waits for the reply. The bridge ingress takes the frame in this order: it checks the lane, the adapter turns the frame into observations (a pure translation; a frame that fails to parse is rejected with a diagnostic), the yield policy decides whether an approval is let through, an approval that carries no tool id is paired with its tool, the frames of one batch are paired, the process that sent the frame is stamped on every observation, write-back routes are registered, and only then are the observations reduced. A blocking frame that gets no route is released with an empty reply, which is no decision. Rules: [Bridge ingress](system.md#bridge-ingress-live-hook), [Requests](reduction.md#requests), [Hook lane yielding](reduction.md#hook-lane-yielding), [Sender process ancestor chain](reduction.md#sender-process-ancestor-chain).

**Handed to the agent.**

- The event names and the fields of each payload.
- Which frames carry no session identity and are dropped.
- How the turn id and the tool id are read from a frame.
- Which pairings the lane needs: tool permissions, form batches.
- The yield rule per session surface.

## State

### Reduction

**Shared part.** Observations reduce straight into the session state: its turns, their activities and the requests waiting for the user. Every rule of that fold is the same for all agents. Identity is composed, never hashed: the session is the product plus the agent's native session id, a turn is the session plus the native turn key, an activity is the turn plus its kind and key, and a request is identified by a key the source can name again. Rules: [Reduction](reduction.md).

**Handed to the agent.**

- The mapping from native ids to the session, turn and activity keys. It is done in the adapter, and Application builds no fallback.

### Judgment

**Shared part.** A session has ended when it had contact and is no longer present; only an explicit end on the source side writes `endedAt`. A later probe can bring it back with its record intact, and a later live event rebuilds the record. A working turn records the process that runs it; when that process is gone or its pid was reused, the turn is declared aborted. A turn that ended accepts no second outcome, except one rejudge from completed to aborted. An interruption is read from the agent's own record, never inferred from hooks. Rules: [Revoking an end](perception.md#revoking-an-end), [Zombie-turn check](perception.md#zombie-turn-check), [Abort](perception.md#abort), [Turn](reduction.md#turn).

**Handed to the agent.**

- What the record writes when the user interrupts a turn.

## Action

### Presentation

**Shared part.** The published snapshot holds the shown sessions: present and fresh. A completion notification is news only for a session that is already shown, or that a live event just brought in; a completion found while hidden is not reported. What each surface offers is in the [support status](../support-status.md). A card shows the user's prompt through a display rule chosen per agent, and the Island orders its list by the start time of the main turn, so that time is the moment the user submits the prompt. Rules: [Bookkeeping](perception.md#bookkeeping).

**Handed to the agent.**

- How the user's prompt must be displayed, for example a wrapper that is stripped.
- What the agent cannot deliver to a given surface.

### User actions

**Shared part.** Every request carries one of three capabilities: `writeBack` (it can be answered here), `dismissOnly` (only a decline or a cancel can be sent) or `sourceOnly` (the user must go back to the agent). A request is pending until it is resolved, and a weaker observation never lowers a capability. A jump goes to one anchor per session: a terminal anchor beats an application anchor, and within a kind the newer one wins. Rules: [Requests](reduction.md#requests), [JumpAnchor](perception.md#jumpanchor).

**Handed to the agent.**

- Which kinds of request the agent produces, and the capability of each.
- The jump targets, which one is pushed by a live frame, and how the others are inferred from the agent's own records.

### Write-back

**Shared part.** At most one submission is in flight per request. For a hook route, success records the decision; for a route the source settles, success means dispatched, and the request closes when the source no longer lists it. A failure leaves the request pending, a lost route revokes the capability, and the end of a turn closes its pending requests. Rules: [Requests](reduction.md#requests), [How writeback works](reduction.md#how-writeback-works).

**Handed to the agent.**

- The channel and the method for each kind of request.

## Runtime

### Side channels

**Shared part.** Quota, token usage and the viewed signal stay out of the session snapshot. The quota coordinator keeps the latest observation per agent and publishes once per ingest. Token usage is counted from the record lines observed while running, with no reading of its own. The viewed signal is a one-shot event that the agent's on-disk state produces; SlashVibe synthesizes no unread state. Rules: [Quota and usage observation](system.md#quota-and-usage-observation-side-channel), [Viewed signal](read-layer.md#star-structure).

**Handed to the agent.**

- The quota source, and when it is read.
- The on-disk state that says the user looked at a session.
- The record fields that token usage is counted from.

### Start, pause and exit

**Shared part.** Startup prepares the consumers and the coordinator first and starts the producers last; pause and exit keep the reverse order that loses no data. A pause hides the presentation first, stops each agent's plane, then the tick engine, the hook transport and the bridge ingress, and downgrades the pending write-back requests to `sourceOnly`; the registry is kept for the resume. An exit suspends, finishes the planes, the engine and the transport, and only then the long-lived consumers, which drain what is buffered. Turning an agent off stops its plane and ends its shown sessions. One instance runs per machine. Rules: [Startup, pause and exit](mechanisms.md#startup-pause-and-exit).

**Handed to the agent.**

- Nothing. The agent's owners, ingress, reachability probe and viewed sources are registered as one plane with the runtime; the evidence source is the shared one.

## How to add an agent

Adding an agent is four pieces of work in this order: find out what the agent supplies, write it down, implement it, and prove it.

1. **Find out.** Walk the twelve steps in order and answer every item under "Handed to the agent" from the agent's own files, hooks and processes. Judge each rule of a shared part by its cause, not by the symptom it was written from: a rule that came from reading files also binds an agent that reads a database when the cause is the same, as with a private format that changes with a version ([Drift Contract for Private-Contract Resources](read-layer.md#drift-contract-for-private-contract-resources)).
2. **Write it down.** Put the answers into one new column of the [agent matrix](../agent-matrix.md) and into the agent's chapter, with one section per step in the order of the steps. Where the agent supplies nothing, write "None" and the reason. Add one column to [Capability by agent](../support-status.md#capability-by-agent).
3. **Implement.** Infrastructure supplies the [data-plane bundle](data-plane.md#data-plane-bundle) and, for an agent with hooks, the three [lane declarations](data-plane.md#hook-lane-declarations); the agent's own owners, ingress, reachability probe and adapter go into a folder named after it, usually under `ReadLayer/` or `Providers/`. The agent writes no evidence source: its reachability probe is its `ChannelProbe`, and `MergingEvidenceSource` takes that and the sessions of a round ([Liveness evidence source protocol](mechanisms.md#liveness-evidence-source-protocol)). Composition registers the agent in one place, its branch of `AgentRegistration.make`, plus `hookSpec` and `hookLane` on `AgentProduct` when it has hooks: the compiler stops there until the new case is handled. Last, extend the places in [Where an agent is registered](data-plane.md#where-an-agent-is-registered) that the compiler does not stop at.
4. **Prove it.** An agent with hooks joins the shared scenarios of the hook lane with samples of its own: one `payloads` and one `contexts` file per scenario under `Tests/Fixtures/AgentMonitor/conformance/<agent>/`. It joins by itself: `ConformanceHarness.binding` is an exhaustive switch over `AgentProduct`, and every agent with a hook lane is in `hookScenarioAgents` unless `hookScenarioExemptions` holds it back with the reason. Until the samples exist, the agent stays exempted there, and a test fails when the samples arrive and the exemption stays. What the shared scenarios do not cover gets a test beside the other agents' tests in `Tests/SlashVibeLogicTests/App/AgentMonitor/`. Last, `./Scripts/testing/run_tests.sh software` and `./Scripts/checks/check_docs.sh --report` report nothing.

The invariant chapters do not change for a new agent. A rule that only one agent can hit is written in that agent's chapter; a rule that a second agent with a different data source would hit too is distilled into the invariant chapter it belongs to (see [Maintenance rules](../design.md#maintenance-rules)).

## Related

- Authority: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/agent-matrix]]
- Related: [[modules/AgentMonitoring/support-status]]
- Implemented by: `Sources/SlashVibeApp/Composition/AgentMonitoringRuntime.swift`
