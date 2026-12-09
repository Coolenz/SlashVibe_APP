# General model and reduction

This chapter is agent-independent: what an observation is, the model it reduces into, and the rules that every agent's observations obey. How presence is derived is in [perception.md](perception.md); what each agent supplies is in its own chapter; the steps are in [process.md](process.md).

## Pipeline and Observation

```text
Provider raw data (hooks, session files, desktop IPC, caches)
        ↓
Infrastructure: the provider adapter or ingress parses, validates and normalizes identity
        ↓
AgentObservation
        ↓
Application: AgentMonitorCoordinator.ingest → AgentObservationReducer → AgentPresenceIndex
        ↓
AgentMonitorSnapshot → Agent Island and the device screen
```

### Sender process ancestor chain

When the hook transport accepts a connection it reads the peer pid from the kernel (`LOCAL_PEERPID`, kernel-proven and not self-reported) and walks the chain upward with `ProcessAncestryWalker`, over pure syscalls: `proc_pidinfo` for the parent pid and the launch time, `proc_pidpath` for the executable and `kern.procargs2` for the command line. The depth is at most 12. The chain head is the relay itself, and one chain is shared by the frames of the connection (`HookIngestFrame.emitterAncestry`). The relay's direct parent is the agent process that invoked the hook; it lands in `Turn.executor` and feeds the [zombie-turn check](perception.md#zombie-turn-check). The bridge ingress logs one `hookLane.ancestry` line per frame, through a logger injected by Composition.

### Observation

`AgentObservation` carries `sessionID`, `occurredAt` (the best known time the fact happened on the agent side), `observedAt` (when SlashVibe received or found it), `evidence` (a direct event or a persisted record) and `payload` (Session, Turn or Activity; a Turn or Activity payload also carries the native `turnKey`, normalized by Infrastructure). An observation states facts seen from the agent side; nothing is sent to the agent through it.

An observation is parsed and validated, but it may still be duplicated, late or out of order, may carry part of the content, or describe the same fact as another source. Application reduces it directly into Domain state and handles these cases.

Two inputs are not observations and never enter the content fold: `SessionLivenessEvent`, the result of a probe (see [Bookkeeping](perception.md#bookkeeping)), and `ResponseRouteUnavailable`, an explicit capability revocation. Every reduction returns `AgentMonitorReduction`; the coordinator executes its effects and publishes one snapshot. `AgentObservationReduction` also carries the disposition of the observation: applied, ignored or rejected.

## Model

```text
AgentPresence
├── SessionDescriptor        title, working directory
├── JumpAnchor?              jump back to the agent
├── surface                  GUI / CLI / unknown
├── approvalMode, approvalsReviewer, rawApprovalPolicy?    see ApprovalMode
├── promptHistory            up to 5 most recent main-turn prompts, old → new
└── turns: [TurnID: Turn]    the main turn and independent subagent turns
    ├── taskPrompt?
    ├── TurnProgress?
    ├── TodoList?
    ├── TurnActivityLog      ToolActivity, SubagentActivity, UserInputActivity
    ├── executor             the agent process record of the hook frame that started the turn
    └── TurnState            working / completed / failed / aborted
```

- With no main turn the session is `ready`. Subagent turns live in the same map and survive on their own until terminal.
- `UserInputInbox` is a view, not a second copy of state: it filters the pending approvals, questions, plan approvals and user actions from `TurnActivityLog`.
- Application keeps a `SessionObservationState` per session beside Presence: `latestAcceptedOccurredAt`, the field priorities of title, working directory and anchor, `orderingStreams` and `turnStates`. It is not published. The presence facts (contacts, end, freeze, probe binding) live in the presence table (see [Bookkeeping](perception.md#bookkeeping)).

## Identity and IDs

- Infrastructure normalizes the native identities. Presence keeps no original field name, and Application builds no fallback.
- `SessionID` is the product plus the native session id. `TurnID` is `SessionID` plus `turnKey`; a turn-scoped payload must carry `turnKey`. `TurnActivityID` is `TurnID` plus the activity kind plus `activityKey`; a tool's `activityKey` is its native tool call id.
- A request is identified by `UserInputID.requestKey`, never by a command-text hash or a random UUID:
  - a hook approval takes the bound tool's `activityKey` (see [Requests](#requests));
  - a sync question takes its tool's `activityKey`; an async question takes the message item id plus the question index, the protocol's own identity string;
  - a request that comes from the agent's native channel keeps that channel's own id type in its key, and its `toolActivityKey` is a separate reference, so one tool can carry several requests.
- `QuestionID` is the native question id, else the question text; `QuestionOptionID` likewise.

## Session

- Any payload opens the content row when the row is absent, except `approvalPolicy`, `surface` and `ended`, which are ignored for an unknown session. The first payload need not be `started`.
- `started` ensures the row and fills the descriptor and the anchor. It never clears or downgrades an existing turn, and a repeat changes nothing.
- **Descriptor.** Only non-nil fields apply. Per field, the newer `occurredAt` wins; at equal times a direct event wins over a persisted record (`ObservationPriority`).
- **Jump anchor.** Kind first: a terminal anchor always beats an application anchor. Within a kind the newer wins, and at equal times the direct event. A missing anchor clears nothing.
- **Surface.** Last writer wins.
- **End.** A candidate that was never in contact is deleted. Otherwise the session is sealed and the presence fold writes `endedAt`; it rejects an end that is not later than the latest contact. A repeated `ended` changes nothing, and a session end produces no drain effect. How an ended session reopens is in [Revoking an end](perception.md#revoking-an-end).
- Process liveness never enters through an observation.

## Turn

- `started` for an unknown main turn creates it as working and retires the previous main turn's completion card; the two times are not compared. `started` for the current main turn only fills a missing prompt.
- A progress, terminal or activity payload whose turn the session does not hold is ignored (`turnNotCurrent`). Nothing creates an implicit turn.
- **Progress** is compared by `ObservationPriority` and does not advance `lastActivityAt`. A terminal turn ignores all progress.
- **Terminal** (`completed`, `failed`, `aborted`) on a working turn (`TurnTerminationReducer`): the pending user input resolves as `resolvedAtSource`, except a plan approval on `.completed`; the response routes drain; `TurnCompletion` (text, `endedAt`) is written; the completion card is upserted. `.aborted` also force-closes the running tools (see [Abort](perception.md#abort)).
- A terminal turn accepts no second outcome, with one exception: a persisted `.aborted` no earlier than the end rejudges `.completed` as `.aborted`.
- `removeCompletion` is produced when a new main turn replaces the old one, and when a session whose turn is terminal leaves the display set (see [Bookkeeping](perception.md#bookkeeping)).
- **To-do list.** `Turn.todoList` is a full snapshot. A newer `occurredAt` replaces it, and an empty list clears it. A terminal turn still accepts a snapshot dated no later than its end. A new main turn starts without one. No item id is invented.
- **Prompt history.** `promptHistory` holds the non-empty `taskPrompt` of main turns, deduplicated by turn, the latest five by `startedAt`, old to new. It exists only in memory.

## Activity

- Tool, subagent and user-input activities belong to one turn and must match its key. `activityKey` identifies one activity within a turn and a kind.
- A terminal turn creates no new activity: a new start is rejected (`turnAlreadyTerminal`), and so is a terminal update for an activity the turn never started (`activityStartMissing`). A late `.ended` or `.failed` of an existing activity is accepted.
- A terminal update that arrives before its start is stashed; the start then builds the activity in its terminal state. A stash whose turn ends first is dropped.
- Repeated observations merge in place and keep the order of first appearance. A terminal activity is not reopened by a late running one; `.failed` refines `.ended`.
- An activity updates `lastActivityAt` only while its turn is working. It never ends the turn.
- A tool observation carries no approval identity. The hook sequence is `PreToolUse`, the permission request, `PostToolUse`; a tool that arrives first only creates the tool activity.
- **Sub-agent.** A sub-agent event is attributed to its parent turn by its agent id, never by the sub-agent's own turn id, so a stop that arrives in the next turn still lands on the parent. A sub-agent start builds a turn-scoped `TurnActivityID` and a session-scoped `SubagentID`.
- **Adapter failure.** `AgentOperation.described` is used only when the source schema offers nothing but a natural-language operation and readable text remains. A known parse failure, a field-type error, a missing required field or text that is empty after trimming makes the adapter reject the observation and record diagnostics (`HookAdapterRejection`); it never degrades to `.described`. A tool that merely lacks an optional input summary is `.tool(name:, inputSummary: nil)`. An unknown envelope kind, or a missing session, turn or activity identity, is rejected the same way.

### Requests

- **Binding.** Runs in `AgentMonitorBridgeIngress` through `HookToolPermissionBinder` (Domain). An approval that carries no tool id (`unbound:` key) is matched to an unpaired `PreToolUse` of the same session and turn by tool name and operation content; first in, first out only inside a group of identical content. An unmatched approval keeps the `unbound:` key. A request from the agent's native channel is not bound this way: it carries `toolActivityKey` and `resolutionAuthority = source`, and the end of its tool does not resolve it.
- `ToolActivity.approvalRequestID` is the back reference, written when the approval is reduced. The approval resolves as `resolvedAtSource` when its tool ends while it is pending, on an explicit resolution, or when the turn ends. A tool start never writes a resolution.
- **Merge.** A repeated `requested` for the same id fills the prompt or upgrades the capability. The same id with a different operation, question structure or tool key is rejected as an identity conflict.
- **Submission types.** `ApprovalSubmission` (approve or deny), `QuestionSubmission`, `PlanApprovalSubmission` and `UserActionDismissal` (decline or cancel). A permission subset or a validity period has no outbound expression, and a form whose fields cannot be kept builds no submission.
- **Capability.** `UserInputResponseCapability` has three values: `writeBack`, `dismissOnly` (only a decline or a cancel can be sent) and `sourceOnly`. A merge keeps the stronger value, and a `.sourceOnly` replay never downgrades; only `ResponseRouteUnavailable` does.
- **Resolution before request.** An explicit resolution may arrive before its request. It is stashed, and the late request is built resolved. The stash lives until the request appears, the turn ends or the next turn starts.
- **After write-back.** A hook write-back records the decision on success. A request whose resolution authority is the source is resolved by the source: success means dispatched, and the request resolves as `resolvedAtSource` when the snapshot no longer lists it. On failure the request stays pending.
- **Explicit over ambiguous.** A later explicit result fills a `resolvedAtSource`, and later ambiguous information does not erase it. Approved and denied for the same approval: the first is kept and the second rejected.
- **Async question.** A submission may carry a subset of the answers, and an empty answer is never reported. Answers accumulate from the write-back receipt and from the source's answer message, and the request resolves only when every question has an answer.
- `UserInputInbox` projects the pending items. A question with a blocking anchor (a sync question) comes before one with a message anchor (an async question).

### Plan approval

- Plan approval is its own kind, `.planApproval`, with several response options; it is not an approval. `PresenceStatus` projects it as `.needsApproval`.
- `PlanApprovalAnchor` is `.toolActivity(key:, toolName:)` for a tool-gated plan or `.assistantMessage(key:)` for a message-gated one; `requestKey` equals `anchor.key`.
- The adapter declares the options (`PlanApprovalResponseOption`: key, title, description, `allowsFeedback`); they are not read from events. `.sourceOnly` implies no options, `.writeBack` implies options with unique keys, and `PlanApprovalSubmission` requires feedback exactly for the options with `allowsFeedback`.
- The plan body is optional. An agent may keep its plan on its own surface and send none with the request: the request is still built, and a surface that shows plan bodies says that this one is not shown there. A missing plan body never rejects a request.
- A plan approval is pending or resolved as `resolvedAtSource`. `TurnTerminationReducer` skips it on `.completed`, so a completed turn keeps its plan card until the next turn replaces it; `.failed`, `.aborted` and session end resolve it.
- A plan approval never writes `ToolActivity.approvalRequestID`.

### ApprovalMode

- Two layers. `ApprovalMode` (`askAlways`, `autoAll`, `autoWithExceptions`, `unknown`) is the only one behavior consumes. `RawApprovalPolicy` (`approvalPolicy`, `sandboxPolicy`) keeps the protocol strings for diagnostics.
- The tier is decided by the agent's single approval-policy string (the mappings are in the agent chapters). A value that cannot be mapped is `unknown`.
- `ApprovalsReviewer` (`user`, `autoReview`, unknown) is a field of its own and does not take part in the tier; an agent without a reviewer concept leaves it unknown. `approvalsAutoDecided` is derived and not stored: `autoAll`, or reviewer `autoReview`. Its consumer is [hook lane yielding](#hook-lane-yielding).
- Reduction. `.approvalPolicy` is a session fill-in attribute: ignored for an unknown session, compared on its own ordering stream by `occurredAt`, and idempotent for an equal value.
- Terms. YOLO means `autoAll`. "Automatic inside the sandbox, asks only for exceptions" is `autoWithExceptions`.

### Hook lane yielding

Yielding is closing the blocking connection and writing no response. The relay's empty stdout means no decision, and the agent runs its own approval flow; a yield is never an approval.

The rule is data each agent declares per session surface (`HookLanePolicy`: `[SessionSurface: always | autoDecidedOnly | never]`). A surface that is not listed is `never`.

| Declared rule | Manual or unknown mode | Auto mode (`approvalsAutoDecided`) |
|---|---|---|
| `always` | Yield; no hook approval card is built | Yield; no hook approval card is built |
| `autoDecidedOnly` | Keep the blocking hook and the card | Yield; no hook approval card is built |
| `never` (the default) | Keep the blocking hook and the card | Keep the blocking hook and the card |

- The surface is `AgentPresence.surface`, fixed once by the persisted discovery. It describes "where the human is"; `approvalsAutoDecided` describes "whether a human is needed", and both branches are kept. The surface is not read from the hook process environment: an agent may replay a session environment snapshot when it starts a hook, which makes frame-level sniffing unreliable.
- A yielded approval is filtered before the binder, the route registration and the delivery, so no card flickers. Questions and plan approvals are not approvals and keep their path.
- When a session is switched into auto mode, the blocking hooks not yet submitted are released and their cards ended. A switch back affects new requests only and restores nothing. Submission and yielding compete for the same request in the route actor, and the one that has begun submitting wins.
- The newness of a policy is compared on the policy stream's own `occurredAt`. An older policy never overwrites a newer one.
- A failure of the agent's native channel restores no yielded hook and neither approves nor denies. A blocking frame that fails to parse, or has no writable input, also returns with no decision.
- `HookLaneYieldEvent` is logged through Composition as `hookLane.yielded`, with the surface.

## Dual-source lifecycle (hook + persisted)

For an agent with both a hook and a persisted source, either source must close a tool or question lifecycle on its own: the hook alone closes it when the user handles it in the agent and the source reports the resolution; the persisted record alone closes it through the replayed tool result or answer. When both arrive, in either order, the reduction is idempotent: no duplicate, no reopening, no running activity left over. A persisted source that only discovers and replays no terminal state is not bound by this rule.

## How writeback works

- `.writeBack` is exposed only when Infrastructure owns a usable response route. A route needs `SessionID`, `turnKey`, `UserInputKind` and `requestKey`, ; its kind is the hook reply or one of the agent's native channels, listed in the agent's Write-back section.
- A submission that returns `.routeUnavailable` revokes the capability within the same user action; the request stays pending and the user can still jump back to the agent.
- Sending a new prompt to the agent is not modeled.

## Related

- Authority: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/design/perception]]
- Related: [[modules/AgentMonitoring/design/process]]
- Implemented by: `Sources/SlashVibeApplication/AgentMonitoring/Observation/`
- Implemented by: `Sources/SlashVibeDomain/Host/AgentMonitoring/Observation/`
