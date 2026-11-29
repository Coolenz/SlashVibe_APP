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

# Part A3–A4 General domain model and reduction invariants (provider-agnostic, must be obeyed)

## A3 General domain model

### Pipeline and Observation

```text
Claude / Codex raw data
                ↓
Infrastructure parses, validates, redacts
                ↓
AgentObservation
                ↓
Application judges duplicates, lateness and the current Turn
                ↓
Construct Domain IDs and directly update AgentPresence
                ↓
UI snapshot
```

`AgentObservation` represents only facts seen from the Agent side and is not responsible for sending content to the Agent.
Application reduces observations directly into Domain state.

**Sender process ancestry chain** (`HookIngestFrame.emitterAncestry`): when the hook transport establishes a
connection it gets the peer PID from the kernel (`LOCAL_PEERPID` — kernel-proven, not a self-reported field), and uses
`ProcessAncestryWalker` (pure syscalls: `proc_pidinfo` ppid + launch time,
`proc_pidpath` executable path, `kern.procargs2` full command line) to walk the chain upward (depth
≤ 12, chain head = the relay itself), shared by frames of the same connection. The calibration corpus for origin determination is provided by
bridge ingress logging one `hookLane.ancestry` line per frame (provider / frameID / chain rendering;
the logging implementation is injected by Composition — the Application layer does not depend on a logging facility); the origin gate and
emitterHeartbeat are built on the same anchor.

`AgentObservation` contains: `sessionID` (which product session it belongs to), `occurredAt` (the best known time the fact occurred on the Agent
side), `observedAt` (the time SlashVibe received or discovered it),
`evidence` (direct event / persisted record), `payload` (typed content of Session / Turn / Activity;
Turn and Activity payloads also carry the native turn key already normalized by Infrastructure
`turnKey`).

An Observation has already been parsed and redacted, but may still be duplicated, late or out of order, provide only part of the content,
or describe the same thing as another source. Application must handle these cases, and Domain does not read raw
JSON, metadata dictionaries, sockets, file offsets or provider-specific fields.

Not all external input is an `AgentObservation`: `SessionLivenessEvent` (the runtime result of SlashVibe
actively checking a process), response route invalidation (explicit capability revocation), completion
dismiss (user intent), collector start/stop and errors (collector health, not disguised as
Session failure). All of the above return `AgentMonitorReduction`, and the outer layer executes effects and then publishes the snapshot
once. `AgentObservationReduction` additionally carries only the observation-specific
applied / ignored / rejected disposition. A pure heartbeat should be handled as a Session
liveness signal, and no empty-semantics observation should be added to Presence.

### Presence structure

```text
AgentPresence
├── SessionDescriptor       title, working directory
├── JumpAnchor?             jump back to the Agent
├── surface                 session surface (GUI / CLI / unknown; consumed by hook yielding and GUI deep-link anchors)
├── approvalMode / approvalsReviewer / rawApprovalPolicy?   approval-tier snapshot (ApprovalMode section below; derives approvalsAutoDecided)
├── promptHistory[0...5]    the most recent main-turn user prompts in this run (old→new)
└── Turn?              the most recent Turn
    ├── userPrompt?
    ├── TurnProgress?
    ├── TodoList?            task list (see [B1 Task list](codex.md#part-b1-codex-implementation))
    ├── TurnActivityLog
    │   ├── ToolActivity
    │   ├── SubagentActivity
    │   └── UserInputActivity
    └── TurnState           working / completed / failed / aborted
```

With no Turn, the Session is ready. `UserInputInbox` is not a second copy of state — it only filters the unresolved Approvals and Questions
from `TurnActivityLog`.

During runtime Application remembers a `SessionObservationState` for each Session (it does not enter
`AgentPresence` and is not published to the UI): `latestAcceptedOccurredAt`, title /
workingDirectory / jumpAnchor Priority, `orderingStreams`, `turnStates` (one
processing record per turn). Presence facts are not here — validity records and probe bindings live in the presence table
(`SessionPresenceRecord`: `PresenceFacts`  +  `SessionProcessLivenessState`),
and are joined with the content table by sessionID. Each record = content presence + this bookkeeping; there is no second
slot that forks by phase.

### Identity and IDs

- Each provider's native identities (Claude `session_id`/`prompt_id`/`tool_use_id`/
  `agent_id`; Codex `session_id`/`turn_id`/`tool_use_id`/`agent_id`) are normalized by
  Infrastructure; Presence does not retain the original field names. No Application
  fallback is designed currently; only when a source with genuinely missing identities is integrated will it be discussed separately.
- `SessionID` consists of the product and the product Session ID; Turn and Activity payloads must carry the
  native `turnKey` normalized by Infrastructure; Application constructs `TurnID` from `SessionID +
  turnKey` and generates no fallback.
- `TurnActivityID` = the current `TurnID` + Activity kind + `activityKey`. A Tool's
  `activityKey` prefers the native `tool_use_id` / `call_id`.
- Hook approval and question `UserInputID.requestKey` = the bound Tool's
  `activityKey`. Codex native approvals use the separate `codex-ipc:int:<id>` /
  `codex-ipc:string:<id>`, preserving the JSON-RPC ID type; `toolActivityKey` references the tool separately,
  and multiple approval requests are allowed for the same tool. Request identity does not use a command-text hash or a random UUID.
- `QuestionID` / `QuestionOptionID` use the key in the observation (the product's native ID or
  the content itself), and no extra synthetic key is invented.
- Confirmed gap: Claude / Codex `PermissionRequest` does not provide `tool_use_id` directly,
  and a single Question / Option is not guaranteed to have a native ID — handle via adjacent Tool observations or
  a stable position within the request.

## A4 General reduction invariants

### Session

- Any observation in the live stream can prove the Session currently exists; the first piece of information need not be
  `started`.
- `evidence` is used to handle content conflicts and does not directly represent Session liveness.
- `started` only ensures the content row exists and fills in the descriptor / anchor, writes no presence fact
  ([A2.1 Bookkeeping](perception.md#a21-bookkeeping-sources-of-presence-facts)), and does not clear the current Turn.
- A record that has ended (`endedAt` written) that receives a direct observation not earlier than `endedAt`
  reopens (whole-row rebuild); an earlier observation is simply ignored.
- The descriptor applies only non-nil fields. title and workingDirectory each
  pick the newer value by `occurredAt`; on equal times the direct event takes priority.
- JumpAnchor uses the same rule of "newer time first, direct first at the same time"; a missing new Anchor
  does not clear an existing value.
- An `ended` earlier than what the Session has already accepted is treated as late and does nothing. A valid `ended` first collects the
  response channels to be cleaned up, then writes `endedAt` (a stale end is rejected by `PresenceFacts.noteSourceEnd`),
  producing one drain effect; a repeated `ended` does not drain again.
- Process discovery / liveness belongs to the Registry and is not disguised as a Presence observation.
- A probe-bound session is saved in the presence-table row's `SessionProcessLivenessState` (pid + launch time);
  `checkedAt` is monotonic, and late check results are ignored. Identity changes are handled per
  [A2.1](perception.md#a21-bookkeeping-sources-of-presence-facts) /
  [A2.4](perception.md#a24-zombie-turn-check): a change of the CLI window
  PID does not override the binding, and a change of the GUI host identity means the agent program restarted, so the rebind is accepted and a
  zombie-turn check is triggered.

### Turn

- Each Session currently keeps only the most recent serial Turn.
- `AgentPresence.promptHistory` is deduplicated by `TurnID`, records only the non-empty `taskPrompt` of main turns, and keeps the most recent 5 in order of
  `startedAt` from old to new; a late prompt fill-in for the same Turn is updated in place. reply,
  progress, tool and subagent task descriptions do not enter this history. It is a runtime session observation fact,
  with no disk persistence or provider history read-back.
- With no current Turn, `started` creates a working Turn with that `TurnID`; when `started` has the same ID as the current
  Turn it only fills in a missing prompt; when `started` points to a different Turn ID with a newer time it creates
  the next turn (before creating, first drain the previous Turn's pending response routes and clean up the previous turn's
  completion notification and resolution tombstones); an earlier old Turn observation is
  ignored.
- When progress arrives with no current Turn, an implicit working Turn is created with the payload's turnKey;
  when a Turn exists, progress / terminal observations whose turnKey does not match are ignored directly.
- progress earlier than the current `startedAt` is ignored; a newer one replaces the old value and updates `lastActivityAt`.
- A terminal Turn can accept late progress within `startedAt...endedAt` and never becomes working again;
  progress later than `endedAt` is ignored.
- When completed / failed arrives with no current Turn → create an implicit Turn and make it terminal immediately;
  when a working Turn receives it, first resolve the remaining UserInput, then write `TurnCompletion`, clean up the response
  channels, and upsert the same completion card.
- A repeated terminal observation does not create a duplicate card; the same outcome can fill in text, and keeps the
  later `endedAt`.
- The `removeCompletion` effect is produced by only two paths: a new main turn replacing the old main turn, and session termination. There is no
  persistent "user handled" suppression marker — a repeated terminal observation only updates the existing card
  and does not pop up a second one.
- On terminal outcome conflict direct takes priority over persisted; at the same level failed takes priority.
- turn `.completed` / `.failed` does not forcibly end Tool/Subagent Activity (the process is still alive,
  and a late `tool_result` can arrive); turn `.aborted` **force-closes running Tools to
  `.aborted`** (see [A2.6 Abort](perception.md#a26-abort-file-side-authoritative-signal-the-reducer-consumes-only-an-explicit-aborted)). A late terminal activity can fill in history (refine the `.aborted`
  placeholder or directly close `.running`), but cannot reopen the Turn.
- A turn-scoped direct observation must carry the native turn key; when it is missing, a new Turn cannot be
  created on that basis.

### Activity

- Tool, Subagent and UserInput all belong to the current Turn; the payload's turnKey must match.
- `activityKey` identifies one specific activity within the same Turn and Activity kind.
- When started arrives with no current Turn → create an implicit working Turn; an Activity observation earlier than the current Turn's
  `startedAt` is ignored; when the current Turn is already terminal no
  new Activity is created (an existing Activity can still accept a late ended / failed).
- In a working Turn, if ended / failed arrives before start → remember the terminal state temporarily;
  after start arrives, directly construct a terminal Activity; if the Turn has ended and no start is found, ignore it.
- Repeated observations merge in place by the same ID without changing first-appearance order; a terminal Activity
  is not reopened by a late running observation.
- An Activity updates `lastActivityAt` only while the Turn is still working; it does not complete the Turn on its own.
- A Tool observation does **not** carry an approval identity, and does **not** declare an approval resolved because of PreToolUse/started.
  The Claude/Codex sequence is `PreToolUse` → `PermissionRequest`
  (writeBack can still block) → `PostToolUse`; a Tool arriving first only creates/updates ToolActivity.
- The Permission→Tool binding is done at Infrastructure inbound: an unpaired PreToolUse within the same turn
  is handed to the following Permission in FIFO order (validating toolName),
  `UserInputActivityObservation.requestKey` = that Tool's `activityKey`.
- Application writes `ToolActivity.approvalRequestID` (the reverse
  reference) during Permission reduction; only when the Tool **ended/failed** and a pending Approval already exists, or an explicit
  resolution / Turn terminal is received, is the approval marked `resolvedAtSource` and
  drained. Writing a resolution tombstone when "the Tool arrived first and the Approval has not yet appeared" is forbidden.
- The above tool reverse-association and tool-end rules apply to existing hooks. Codex IPC approvals use the forward
  `toolActivityKey` and `resolutionAuthority = source`, do not occupy the single-valued reverse association,
  and tool end cannot resolve a native approval; only a source confirmation or session/turn termination can end the card.
- Subagent started constructs both a turn-scoped `TurnActivityID` and a session-scoped
  `SubagentID`; the observation is rejected when the same activityKey points to different productSubagentIDs.
- operation, role and taskDescription can be filled in from nil; when the same Activity ID has two
  incompatible non-empty values, the observation is rejected and an identity-correlation error is recorded.

### Adapter failure and `AgentOperation.described`

- `.described` is used only when the source schema itself provides only a natural-language operation and non-empty
  readable content remains after redaction.
- Known parse failures, field-type errors, missing required fields, or content empty after redaction → the adapter must
  reject the observation and record diagnostics, and must not degrade to `.described`.
- When a Tool merely lacks an optional input summary, use `.tool(name: ..., inputSummary: nil)`.
- Contract errors such as an unknown envelope kind or missing Session / Turn / Activity identity are still
  rejected directly.

### Approval / Question

- `requestKey` uses the same value as `UserInputID.requestKey`; existing hook approvals and
  questions equal `toolActivityKey`, while the two keys of a native IPC approval are independent.
- `ApprovalRequest` explicitly carries `toolActivityKey` (a hard reference, not a content fingerprint);
  `QuestionRequest` carries `QuestionAnchor` (sync question `.toolActivity(key:)` /
  async question `.assistantMessage(key:)`, key == requestKey, see the next section).
- A repeated requested observation of the same request is used to fill in the prompt or upgrade
  `responseCapability`; if the same ID describes a different operation / Question structure /
  `toolActivityKey` → refuse to merge and record diagnostics.
- An ordinary `.sourceOnly` replay cannot downgrade `.writeBack`. Only an explicit route
  unavailable revokes the capability; a timeout or transport failure cannot prove the route is permanently
  invalid. A later authoritative `.writeBack` observation can upgrade again.
- An explicit resolution observation can arrive before requested and be held; a late
  requested is directly constructed as an already-resolved Activity. **Tool started must not** create such a tombstone.
  The temporary record is kept until the request appears, the Turn ends or the next Turn starts, with no fixed timeout.
- A terminal Turn does not create new pending requests; existing requests can still fill in content or an explicit resolution.
- After a Hook writeback succeeds the decision is recorded. A successful Codex native approval RPC only means dispatched, and it still waits for the native request
  to disappear before recording `resolvedAtSource`, and approval or denial cannot be inferred. On failure the request stays pending.
- If at first only "no longer waiting" is known and an explicit confirmation arrives later, fill in the record with the explicit result; later
  ambiguous information cannot erase a known result. If the same Approval is reported both approved and denied → keep the accepted
  result, reject the conflicting observation, and record diagnostics.
- On Turn terminal (completed / failed / aborted), the remaining pending requests are terminated as
  `resolvedAtSource`.

### Plan Approval

Plan approval is the "plan approval" the agent requests from the user when switching from plan mode to execute mode,
with semantics different from ordinary tool approval (possibly not tool-gated / multi-option writeback), so it has its own
`UserInputKind = .planApproval` and does not reuse `.approval`.

- **Identity**: `PlanApprovalAnchor` — `.toolActivity(key:, toolName:)` (tool-gated,
  key == requestKey == the bound Tool's `activityKey`) or `.assistantMessage(key:)`
  (message-gated, key == requestKey == message id). `UserInputID.requestKey` ==
  `anchor.key`.
- **Response options**: `PlanApprovalResponseOption { key, title, description? }`
  declared by the adapter per the provider contract, **not** extracted from hook/rollout events (they do not have it).
  Invariants (enforced by `PlanApprovalRequest.init` / `PlanApprovalRequestObservation.init`):
  `.sourceOnly` implies options are empty; `.writeBack` implies options are non-empty; option `key` is unique.
- **Lifecycle: strictly two-state** — pending = `resolution == nil`; not pending =
  `resolution != nil`, uniformly written as `UserInputResolution.resolvedAtSource(at:)`. No new
  approved/deferred/superseded/expired enum is added (no consumer). Closing paths:
  - Claude writeback succeeds → coordinator effect→commit;
  - Claude `PostToolUse(ExitPlanMode)` → the adapter emits the generic `.resolvedAtSource` (idempotent);
  - Codex's subsequent `task_started` → the turn replacement implicitly removes the old plan (**no explicit resolve needed**);
  - End of lifecycle (`.failed` / `.aborted` / session end) → `TurnTerminationReducer`;
  - route unavailable degradation → stays pending (no resolve).
- **Terminalizer `.completed` skip**: when `outcome == .completed`, `TurnTerminationReducer`
  **skips** `.planApproval` requests (no resolve, no drain).
  Codex `task_complete` goes through `.completed` — at present no signal can confirm whether the user approved in the Codex.app
  GUI, so skip makes the card **hold** (stay pending); when a later `task_started` comes up,
  the old plan is implicitly moved out of view along with the old turn replacement. `.failed` / `.aborted` still resolve + drain normally.
  It is a no-op for Claude (the happy-path writeback already resolved first; deny does not go through `.completed`).
  **No ingress-layer explicit resolve correlation is added** — that would conflict with the conclusion "no explicit resolve needed".
- **Does not write `ToolActivity.approvalRequestID`**: that field's precondition is locked to `kind == .approval`;
  even when plan approval is tool-gated (Claude), it does not use the tool reverse link.
- **Reduction**: `AgentObservationReducer.buildRequest` / `hasSameIdentity` /
  `UserInputActivity.mergeRequest` explicitly add `(.planApproval, .planApproval)`:
  the same anchor + the same plan merge (duplicate); the same anchor with a different plan → identity conflict reject;
  capability merge — a `.writeBack` upgrade keeps its options, and `.sourceOnly` does not lower `.writeBack`.
  `markResponseRouteUnavailable` downgrades a `.writeBack` plan approval to `.sourceOnly` and
  clears the options (the init invariant requires sourceOnly options to be empty).
- **PresenceStatus**: projects to `.needsApproval` (no new `.needsPlanApproval`).
  `UserInputInbox.pendingPlanApprovals` projection; Island display priority is
  plan approval → tool approval → question. Plan approval **does not enter the generic Approve All**
  (different responses cannot be safely folded in batch).

### Async Question (Codex async question)

The questions of Codex `request_user_input_async` are delivered with the assistant message entry, and the tool returns immediately
without blocking the turn; for the external contract (marker envelope, steer minimum parameters, model-catalog threshold) see
[codex-contracts.md "Lifecycle and writeback contract of async questions"](codex-contracts.md#lifecycle-and-writeback-contract-of-async-questions-c06).

- **Anchor**: `QuestionAnchor` — sync question `.toolActivity(key:)` (existing semantics unchanged),
  async question `.assistantMessage(key:)` (key == requestKey == message entry id). The question identity
  (questionKey) directly takes the identity string in the desktop protocol `["request_user_input_async",entry id,index]`
  — inbound parsing, card-close matching and the writeback envelope share the same string, with zero mapping layers.
- **Ordering**: `UserInputInbox.nextQuestion` puts blocking anchors first (the engine pauses while a sync question is suspended),
  message anchors come after; within the same group first-appearance order is kept. Blocking-ness is derived from the anchor, with no separate field.
- **Partial submission**: an async question's `QuestionSubmission` may carry only the answered questions (an empty submission is rejected);
  a sync question still requires the whole set. Empty answers are never reported — for the same question the last submission wins, and an empty answer would overwrite
  an answer already submitted on the source side. Writeback injects the marker envelope via `thread-follower-steer-turn`; when the turn has ended
  the host rejects ("active turn already ended"), handled as an ordinary submission failure (stays pending).
- **Per-question accumulation and card closing**: `UserInputActivity.answeredQuestions` records answered questions (later overriding
  earlier); **only when all questions have answers does it resolve (`.questionAnswered`) and drain**. Accumulation has two sources
  — the marker envelope message in the rollout (`.questionAnswers` observation) and optimistic bookkeeping after a successful submission on the island
  (coordinator ingest, with no reconciliation code; the answer text is the writeback port's **same-origin translation
  receipt** — `UserInputWritebackPort.submit(QuestionSubmission)` returns the answered list the lane translated in the same
  envelope format, the coordination layer does not know the provider protocol format, and the later real marker merges idempotently with the optimistic
  text of the same value). Partial coverage stays pending; a turn terminal falls back to
  `resolvedAtSource` (exactly aligned with the native "clear questions at turn end", no timeout). A sync question does not accept
  `.questionAnswers` updates (the whole-set submission semantics are carried by resolution, and the reducer rejects).
- **UI**: an async question card displaces the working card (same as sync); options are suggestions + free text is always allowed (the parsing side
  appends a freeform fallback); skip = local collapse (produces no answer or resolution, and the request stays unanswered).
  The card face for partial answering is projected by `UserInputInbox.pendingQuestionStates` by per-question answered state
  (answered questions collapse into read-only rows, an `answered N/M` count, and the button becomes "Submit remaining", aligned with the
  native panel showing only unanswered questions); the card is closed only when all are answered.
- **Capability**: rollout card-building is always sourceOnly; for GUI sessions the IPC lane ingress upgrades to
  `.writeBack` and registers `CodexIPCSteerRoute` (conversation + cwd, with cwd taken from the presence
  working directory to construct restoreMessage). CLI sessions are read-only.

### MCP Elicitation (userAction / persist tier)

**Claude elicitation (reminder only)**: form and URL both reuse
`.userAction` / `.sourceOnly` / `.mainWindow`, showing the MCP server name and a short prompt,
clicking the card header goes back to Claude, and web pages are also opened by Claude. The URL, form schema, field summary and answers
do not enter the business model; no new URL destination is added, and no filling in or writeback on the island is provided.

`Elicitation` / `ElicitationResult` are registered as non-blocking hooks, with the relay emitting empty stdout and exit 0,
keeping Claude's native popup. A URL is paired by server + `elicitation_id`; a form has no request ID,
and two consecutive requests in the same turn can have exactly identical JSON, so the adapter gives only a
`claude-elicitation-form:<server>` grouping key, and Application `ClaudeElicitationTracker`
maintains the pending count and current batch identity per session/turn/server: the first frame generates a new requestKey,
while the same group is still pending one reminder is kept, and the card is closed only when all Results have arrived; the next batch generates an identity again.
Repeated delivery of the same frameID within that turn does not increase or decrease the count, and turn/session terminals clean up pairing state.
The grouping key is used only for inbound pairing and must be replaced with the batch identity before entering Presence.

Both kinds of Result record `.resolvedAtSource`, meaning only that the native request has been handled; a URL accept
may be earlier than the external authorization completing. Notification does not participate in card building or closing, and turn/session terminals use the existing
wrap-up. Real CLI 2.1.283 form/url × accept/decline/cancel samples and a repeated form
reminder in the same turn are covered by fixture tests.

**Known host gap (Claude Desktop)**: the embedded Agent
SDK (0.3.281) of Desktop (3p deployment, kernel 2.1.275) automatically declines within about 40ms when the host provides no `onElicitation` callback
(upstream defect report claude-code#89858), and this `decline` does not represent a user action; the manual
Accept path is to be accepted after Desktop wires up the form UI.

The following Codex classification and response rules remain independent:

Codex desktop routes MCP-related user requests uniformly through `mcpServer/elicitation/request` (tool approval,
form, link authorization and identity verification share the envelope and writeback method). For the external contract (shape of the communicated content,
writeback envelope, owner handling order, policy of handing off to the host) see
[codex-contracts.md "Shape and writeback contract of MCP elicitation"](codex-contracts.md#shape-and-writeback-contract-of-mcp-elicitation-c08c11);
this section records only the Domain form.

- **Classification** (adapter side, communicated content → kind): decided by the `_meta.codex_approval_kind` marker
  first and mode second, **not by method name** (all four forms share one method); within the form family
  an empty / non-empty requestedSchema only affects prompt.detail (field-name summary) and does not affect where the kind lands.
  `mcp_tool_call` → `.approval` (operation = `.described(message)` shows the engine
  message directly, with no tool-name extraction — message is required by the protocol and
  carries source information itself, and extraction only introduces assumptions sampled per family; `AgentOperation.mcpTool` has
  no producer and is to be deleted); mode=form (including a pure confirmation with an empty schema and no marker) →
  `.userAction` (destination=mainWindow); mode=openai/userVerification →
  `.userAction` (nativeApp). The C10 url family and the connectorAuth / toolSuggestion / browserAuth
  families do not build cards (the adapter ignores them and records an ignore reason; the url destination
  is not modeled, to be added by the empirical shape on integration).
- **persist tier**: `ApprovalPersistence` models only `session`; `always` (cross-session authorization written to
  config) is not offered on the island and does not enter Domain, and the adapter filters it out of `_meta.persist`.
  `ApprovalRequest.availablePersistence` (values can only be {session} or the empty set, where the empty set = allow once) merges
  by union; `ApprovalSubmission.persistence` must match it, and only approve can carry it
  (deny is always nil).
- **userAction type**: `UserActionRequest` (id/requestedAt/server/
  responseCapability/prompt) + `UserActionPrompt` (message/detail/Destination
  mainWindow|nativeApp). `server` attribution is the same as for `.mcpTool` (phishing criterion), constant within the same request
  identity (merge precondition) and not mixed into message. Domain does not carry the requestedSchema body or the `_meta` in the communicated content;
  redaction is in the adapter (a field-name summary of the form goes into detail).
- **Three capability values**: `UserInputResponseCapability` adds `.dismissOnly` (can only
  submit cancel-type responses, with the main action completed elsewhere); partial order writeBack > dismissOnly >
  sourceOnly, merge takes the stronger, and sourceOnly does not mask a later dismissOnly (the existing B3 rule).
  kind × capability closed on both sides: userAction is always dismissOnly or sourceOnly,
  approval / question / planApproval are always writeBack or sourceOnly — each Request and
  RequestObservation init validates this, so an adapter mapping bug cannot create a combination that does not exist semantically.
- **dismiss writeback**: `UserActionDismissal` (the two actions decline / cancel are
  different signals to the server — explicit refusal vs interaction withdrawn — and both are proven deliverable); `defaultDismissalAction`
  is derived by destination (form → decline — the desktop
  form panel's "Skip" sends `decline`, with the same meaning as Decline on the island; original-app verification → cancel), consumed by the single-button UI.
  The resolution records `.userActionDismissed(action:at:)`, with the same ordering semantics as `.resolvedAtSource` as for
  `.approval` (an explicit result is not overridden by the snapshot disappearing). Writeback goes through the fourth
  overload.
- **lane implementation**: `CodexIPCApprovalIngress` reconciles both families to build cards and registers routes
  (a registration failure downgrades to sourceOnly); no tool name is extracted, and `.described(message)` is shown directly
  (reason has the same source message, consumed by the device-side screen projection). For the writeback method, envelope shape and
  `_meta.persist` normalization see
  [codex-contracts "Shape and writeback contract of MCP elicitation"](codex-contracts.md#shape-and-writeback-contract-of-mcp-elicitation-c08c11).
- **Codex identity and lifecycle**: requestKey = elicitation requestId stringified (the type sent on writeback
  follows the protocol original held by the Infrastructure route, a String|int two-state). The only card-building
  data source is the IPC snapshot `requests[]` (rollout does not record elicitation and hooks cannot see it; on disconnect
  there is no offline fallback, i.e. downgrade to sourceOnly); three sources close a card: the snapshot requests disappearing →
  `.resolvedAtSource`, a successful dismiss submission on the island → optimistically recorded as dismissed (`{ok:true}` only
  means dispatched, re-checked by the snapshot disappearing), and the turn-terminal fallback.
- **Projection**: `UserInputInbox.pendingUserActions` (first-appearance order); card ordering is
  plan → approval → userAction → question (a layering of "what is blocking the agent": mode gating
  always first, then those that block the turn but can close the loop, then those that block the turn and need to be completed elsewhere, and async questions that do not block the turn last).
  PresenceStatus reuses `.needsApproval` (no new status case; card face and copy are
  distinguished by Presentation per kind); the island card is a reminder card (server + description + destination hint, jump goes through
  the card header jump; with `dismissOnly` the single button consumes the default cancel action). The MCP approval card uses the existing approval
  card rendering (`.described` message shown directly, and a secondary "Allow this
  conversation" button appears when a session tier is declared).

### ApprovalMode (session approval tier)

The modeling motive is the hang risk: a blocking hook jumps in front of an approval step that did not need a human and waits for a human.
The criterion is "who originally arbitrates this approval step", not how strict the approval policy is.

Two-layer reduction:

- **Tier `ApprovalMode`** (the only one consumed by behavior): `askAlways` (every action needing confirmation
  asks a human) / `autoAll` (fully automatic, i.e. YOLO) / `autoWithExceptions` (the agent decides on its own,
  exceptions ask a human) / `unknown` (cannot be read or mapped). Combinations that cannot be mapped are always
  `unknown`, preferring no mode label over a hard guess; the UI consumes only this enum and does not combine raw fields to judge.
- **Raw value `RawApprovalPolicy { approvalPolicy?, sandboxPolicy? }`**: the protocol
  strings are stored as is, for diagnostic display only. The tier is decided by the single approval-policy string (codex
  `approval_policy` / claude `permission_mode`); codex's
  `sandbox_policy.type` does not take part in tier reduction and goes only into the raw value.

**The arbiter `ApprovalsReviewer`** (codex `approvals_reviewer`: `user` /
  `autoReview` / `unknown`) is a first-class field of `AgentPresence`, alongside `approvalMode`.
  The two middle tiers of the codex GUI ("request approval" / "approve for me") differ on the protocol by just this one
  field: for `on-request + auto_review` escalation approvals are decided automatically by the Guardian, and a blocking
  hook card would hang it. The derived condition `approvalsAutoDecided` (= `approvalMode ==
.autoAll || approvalsReviewer == .autoReview`) is consumed by hook lane yield decisions, notification
noise reduction and in-loop verification monitoring, and is not stored. The reviewer does not take part in tier reduction — the tier is stable
and does not jump when switching between the two middle GUI tiers.

**Observation and reduction**: `SessionObservation.approvalPolicy(mode, raw:,
reviewer:)` is a session-level fill-in attribute, isomorphic to descriptor / jumpAnchor:

- Not liveness evidence: ignored when the session does not exist, and no implicit session is created;
- A late old snapshot does not roll back (the `occurredAt` criterion, same as mergeJumpAnchor); a change in either reviewer
  or raw is re-committed, and identical values are idempotent;
- No "change event" is modeled: the policy snapshot is state, and repeated delivery is absorbed by idempotency.

**Terminology convention**: YOLO always means `autoAll` (codex `never`, GUI "Full access");
"automatic inside the sandbox, ask a human only for exceptions" (`on-request` / `acceptEdits` / `auto`) is called
`autoWithExceptions`, not YOLO.

**UI consumption**: the card-header badge chip only marks "this session is running automatically" — `autoAll` → `AUTO`,
`autoWithExceptions` → `AUTO·ASK`; `askAlways` and `unknown` are not rendered (preferring no label,
the same discipline as the nil-silent contract of `accountQuota`).

### Dual-source lifecycle (hook + persisted)

For providers declaring both hook and persisted sources (Codex hook+rollout, Claude
hook+transcript): **either source must close the tool / question lifecycle independently** — when the hook
arrives alone it closes (the user handles it in the actual agent, and the source reports resolution); when persisted
arrives alone it also closes (file-side replay of tool_result / answers produces a terminal state); when the two sources mix and
arrive in either order, reduction must be idempotent — no duplicates, no reopening, no leftover running activity. If the persisted
source only does discovery (does not replay terminal states), this requirement does not apply (directory-page card building is like this).

### How writeback works

`UserInputResponseCapability`: `.writeBack` (can be submitted in SlashVibe) /
`.sourceOnly` (can only display and jump back to the Agent). `.writeBack` can be exposed only when Infrastructure
already owns a usable response route. A response route needs at least `SessionID + turnKey +
UserInputKind + requestKey`; when the merged request key of dual sources differs from the original route key,
an alias must be established first. A submission returning `.routeUnavailable` → the writeback capability is explicitly revoked within the same user operation
and one consolidated snapshot is published; the request stays pending, and the user can still jump back to the original Agent.

Proactively sending a brand-new prompt to the Agent is not modeled yet. A separate Submission
and messaging port should be used in the future, rather than disguising it as an Observation.

### Hook lane yielding

Yielding is closing the blocking connection and writing no response. The relay's empty stdout means no decision, and Codex
continues automatic review or native user approval; yielding must not be interpreted as approval.

| Source | Manual or unknown mode | Auto mode (`approvalsAutoDecided`) |
|---|---|---|
| Codex GUI (surface `.gui`) | Yield; the approval card comes from native IPC | Yield; the approval card comes from native IPC |
| Codex surface unknown (`.unknown`) | Yield (GUI is the safe default) | Yield, no hook approval card built |
| Codex CLI (surface `.cli`) | Keep blocking hook and Island writeback | Yield, no hook approval card built |
| Other providers | Keep existing behavior | Keep existing behavior |

- The GUI determination is based on the **session surface** (`SessionSurface`, `AgentPresence.surface`):
  rollout discovery determines it once at registration by the same branch as the discovery condition (window held → `.cli`, not held
  and GUI running → `.gui`, directory card → `.gui`), and hook lane yielding and jump-anchor derivation consume
  that field uniformly. When the surface is unknown, yield (GUI is the safe default; for a CLI session, in the race window of about 0~13 seconds before registration completes
  approvals fall back to codex's own terminal prompt). Do not determine the surface by sniffing the hook process environment (the
  isDesktop approach): the codex engine replays a session environment snapshot when it launches hooks, so frame-level sniffing
  is unreliable. The surface describes "where the human is",
  orthogonal to `approvalsAutoDecided`'s "whether a human is needed", and both branches are kept.
- Codex yield requests are filtered before the binder, route registration and observation delivery, avoiding card flicker.
  Rollout `require_escalated` only records tool intent and does not build a separate approval card. Sync question and
  planApproval keep the original path.
- When a CLI is manually switched to auto, the not-yet-submitted blocking hooks are released and the corresponding cards ended; switching from auto to manual only
  affects new requests and does not restore requests that have already yielded. Submission and yielding compete for the same request in the route actor,
  and the one that has begun submitting takes priority. If the surface is unchanged the yield policy is unchanged, and a mode change does not change the hook policy.
- The newness of the Codex policy is compared by the policy stream's own occurredAt; a live IPC or card-close event being newer
  cannot invalidate a valid rollout mode switch read later. An old policy still cannot overwrite a new policy.
- An IPC failure does not restore the GUI blocking hook, and neither approves nor denies automatically. If a Codex blocking frame fails to parse
  or has no writable input, it likewise returns with no decision, avoiding a block that nobody can handle.
- `HookLaneYieldEvent` is logged via Composition as `hookLane.yielded` (including `surface=`;
  the proportion of `unknown` is the hit rate of the pre-registration race window).

### UI projection (collapsed card summary)

- **All cards** carry a persistent `you: <user_prompt>` line (the `IslandCompactSummary` pure-function
  projection, unit-testable): shown both collapsed and expanded, not closed with the accordion, with a slightly dimmer line color
  (`textMuted`). The prompt comes from `taskPrompt` after attachment wrappers are stripped (the stripping rules are dispatched per
  provider, see [Codex prompt stripping](codex.md#codex-prompt-attachment-stripping-display-rule)).
- Below the `you:` line a session card has an **agent line** (slightly brighter `textSecondary`): completed →
  reply, failed → error (`#FFB4B4`), working → the latest `TurnProgress` narration (falling back to
  tools/subs chips when absent), ready / aborted → none.
- When expanded, the agent line **lifts the single-line truncation in place to show the full text** (height capped at 120pt, scrolling internally when too long),
  and the task / tool / subagent activity areas fade in below it.
- approval / answer are blocking cards, normally kept expanded: the collapsed state has **only** the `you:` line,
  and permission / question and action buttons appear only in the expanded detail.
- The task-list step line of a working card (`x/y · current step`) stays below the summary, and the expanded `TASKS`
  area is unchanged.
- **List ordering**: the full presence set is sorted in descending order by the **time of the user's most recent prompt**
  (main turn `startedAt`), **regardless of state** — the agent's own activity does not raise the order;
  with no main turn fall back to `lastActivityAt`, with ties broken by `lastActivityAt` and then by session id
  (a deterministic tie-breaker, so cards with the same key do not swap positions every 3s;
  `AgentIslandModel.userPromptRecency`).

## Related

- Related: [[modules/AgentMonitoring/design]]
- Implemented by: `Sources/SlashVibeDomain/AgentMonitoring/Observation/`
- Implemented by: `Sources/SlashVibeDomain/AgentMonitoring/Presence/`
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Observation/`
