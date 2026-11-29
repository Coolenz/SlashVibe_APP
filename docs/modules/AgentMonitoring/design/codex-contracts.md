---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: AgentMonitoring
tags:
  - agent-monitor
  - codex
  - hooks
  - user-input
---

# Codex external contracts: monitoring points and response paths (C01–C13)

A single user interaction may leave behind tool calls, hooks, host requests and session records at the same time. SlashVibe obtains different information from these entry points and then correlates them into the same pending item.

This chapter is the companion contract layer of [codex.md](codex.md) (B1): B1 maintains SlashVibe's reduction and response rules, and this chapter maintains the source-code basis of Codex-side external mechanisms. It is organized around the event catalog: the [monitoring point catalog](#monitoring-point-catalog-c01c13) registers by number C01–C13 each kind of behavior requiring user handling (event, whether it goes through Hook, response path, current status), with messages and auxiliary events in a separate table; the in-depth mechanism sections expand by number. Domain and reduction rules follow [design.md](../design.md); for cross-Agent capability comparison see [the current capability comparison in overview](../overview.md#current-capability-comparison). C numbers are also cited by the overview.md capability comparison, the providers.md mapping boundaries and task documents, so update the citing parties before renumbering.

## Current implementation

The Codex open-source baseline for the citations in this chapter is [`7498521d288b9b3b96ffba4eedf089d8d6e06a84`](https://github.com/openai/codex/tree/7498521d288b9b3b96ffba4eedf089d8d6e06a84). The links at the end are pinned to that commit, so they remain traceable after temporary clone directories are cleaned up.

The following distinguishes three kinds of evidence: **upstream source confirmed** describes the execution path at that commit; **existing project implementation** says SlashVibe already has parsing or response code; **end-to-end verification** says the operation actually succeeded on the specified host. How the catalog status column combines them: wired in (project implementation + verification status), sampled only, gap (the behavior is evidenced to exist, but we do not support it yet), not wired in.

### What each of the four entry points provides

| Entry | Who produces, who receives | SlashVibe's use | Response capability |
|---|---|---|---|
| Hook | Codex calls a local script from the config | Receives session, turn, tool and subagent events | For GUI surfaces (including undecided) approval always yields; for CLI manual mode `PermissionRequest` waits for a decision on the island |
| Rollout | The engine writes the session JSONL, SlashVibe reads it | Fills in activity, questions, plans and approval tier | Provides content and correlation keys; reading the file itself has no response handle |
| App-server protocol | The engine sends requests / notifications over the host connection | Interprets the meaning of events such as `item/...` | The host can answer requests; SlashVibe currently connects indirectly through desktop IPC |
| Desktop IPC | The desktop host sends session snapshots and patches to followers | Gets pending requests and tracks their removal | Sync questions and command / file approvals are submitted through separate follower methods |

Processes, GUI lists and file-holding relationships are used to judge whether a session is present; for the rules see [the perception channels in codex.md](codex.md). This liveness evidence is handled separately from "needs user input".

For the install manifest see [HookConfigInstaller](../../../../Sources/SlashVibeInfrastructure/AgentMonitoring/Hooks/HookConfigInstaller.swift). Codex currently installs eight kinds of hooks, and only `PermissionRequest` waits for a user decision; the matcher of tool events is `.*`. `SessionEnd` is not installed, and exit and archiving are handled by other evidence.

**The approval subscription is independent of questions.** [CodexIPCApprovalIngress](../../../../Sources/SlashVibeApplication/AgentMonitoring/Writeback/CodexIPCApprovalIngress.swift) holds a follow for Codex sessions that still have an active turn in monitoring, shares the [IPC client](../../../../Sources/SlashVibeInfrastructure/AgentMonitoring/IPC/CodexIPCReplyClient.swift) with question, and releases subscriptions separately. Sessions not in monitoring and CLI sessions without a desktop owner remain out of scope. Quota reading goes through an independent app-server channel.

## Monitoring point catalog (C01–C13)

Each row registers one kind of behavior requiring user handling. `item/...` and `mcpServer/...` are the public protocol names between the engine and the host; desktop responses go through the private `thread-follower-*` methods, the two being different boundaries whose method names are not interchangeable.

| Number · behavior | Domain | Event / data | Goes through Hook | Response path | Status |
|---|---|---|---|---|---|
| C01 Command execution needs approval | `.approval` | `item/commandExecution/requestApproval` | When approval is needed, `PermissionRequest` runs first (tool often Bash) | GUI: `thread-follower-command-approval-decision`; CLI manual: hook stdout | Wired in: GUI native subscription card building + writeback, hook yield; CLI manual hook card kept |
| C02 File modification needs approval | `.approval` | `item/fileChange/requestApproval` | Same as C01 (apply_patch) | GUI: `thread-follower-file-approval-decision` | Same as C01 |
| C03 Network destination access needs approval | `.approval` | Same method as C01, with `networkApprovalContext` | managed-network approval may enter `PermissionRequest` | Same as C01; the card shows the target host, command text alone is not enough | Wired in: same path as C01 |
| C04 Request for extra read/write directories / network permissions | `.approval`; gaps in subset and validity expression | `item/permissions/requestApproval` | Upstream actually calls bypass `PermissionRequest` (see the [exception](#exception-for-extra-permission-requests-c04)), with generic pre/post-tool hooks | `thread-follower-permissions-request-approval-response` (returns permission subset + validity) | Trigger not evidenced (observation coverage = first-seen log, no real sample on this machine); the trigger source `request_permissions` tool is an experimental switch off by default (see the exception section), conclusion: ignore for now and reassess when encountered; the response first needs the business contract for subset selection |
| C05 Synchronous question to the user | `.question` | `request_user_input` → `item/tool/requestUserInput` | Has Pre / PostToolUse; the answer does not go through `PermissionRequest` | `thread-follower-submit-user-input` | Wired in: rollout card building + IPC writeback; CLI read-only (answered in the terminal) |
| C06 Async question mid-work | `.question` (message anchor) | `request_user_input_async` → async AgentMessage (delivered via `item/started` / `completed`) | Separate channel, different from C05 | `thread-follower-steer-turn` + marker envelope | Wired in: rollout card building + IPC steer writeback (partial submission is legal, full coverage retires the card); CLI read-only. The desktop panel does not collapse on external writeback, see the desktop interaction section. The response of C05 cannot be reused |
| C07 Plan confirmation | `.planApproval` | Desktop `item/plan/requestImplementation` (synthesized locally on the desktop, not a protocol request); rollout `<proposed_plan>` | A desktop-synthesized request, outside the tool-approval hook | No external path: approval = a desktop-internal action (local card retirement + mode switch + synthesized message starting the turn); `start-turn` / `update-thread-settings` are not accepted by the desktop | A read-only plan card is the terminal state of the current version, to be reassessed once upstream opens external methods; it is not Claude's ExitPlanMode and cannot be answered like an ordinary approval |
| C08 MCP tool call needs approval | Classified as approval / question by semantics | An MCP call needing approval may enter the tool approval flow | Upstream has a `McpToolCall`→`PermissionRequest` branch; not all MCP confirmations are covered | Pick the corresponding interface of hook / C05 / C09 according to the request actually received | Hook generic capability exists; desktop evidence: GUI-side MCP tool approval is `mcpServer/elicitation/request` (`_meta.codex_approval_kind=mcp_tool_call`, empty schema, pure confirmation), with the same envelope and writeback method as C09; wired in (same lane as C09: `.approval` + `.mcpTool` classification + session tier) |
| C09 MCP server asks for information / confirmation | Simple question → question; others must be classified | `mcpServer/elicitation/request` (mode=form etc., with field requirements) | An independent request, outside `PermissionRequest` | `thread-follower-submit-mcp-server-elicitation-response` | Wired in: the form and the approval family share the same envelope, accept / decline both paths verified; IPC snapshot card building (tool approval → `.approval`, form → `.userAction` jumping to the main window) + on-island Decline / Approve / session tier, with the island card disappearing with the snapshot after filling in the main window; the card-building data source is only the IPC snapshot (rollout does not record elicitation, hook cannot see it). Regression: `CodexIPCElicititationLaneTests` |
| C10 MCP login / link authorization | External handling reminder: Domain gap | Same as C09, mode=url (url / elicitationId) | Same as C09 | Open the link; the protocol reply and authorization completion are handled separately | Not wired in; the url + elicitationId shape and the connectorAuth equivalent request family (owner merges the response) are verified from the asar + upstream source; no card is built (the adapter ignores it and records an ignore reason), and the url destination shape will be added at wiring time |
| C11 Identity verification request | External handling reminder: Domain gap | Same as C09, mode=openai/userVerification | No confirmed usable hook entry | The original app's verification flow; an external accept is silently dropped by the owner (no error, not dispatched, verified from asar); decline / cancel are not blocked | Not wired in; normal completion goes through the host's native verification flow (not through the app-server response), and the engine side also requires the server to declare the OpenAI extension, otherwise it Cancels directly without handing it to the host |
| C12 Option picker / guidance and environment setup | Classified by content, samples pending | `item/tool/requestOptionPicker`; tool `request_option_picker` etc. | Whether the hook triggers is unverified | Native has a dedicated reply; the follower usable path is unconfirmed | Desktop handling code confirmed; trigger conditions and snapshot visibility pending sampling |
| C13 Computer use / browser access confirmation | `.approval` (`.mcpTool`, same as C08) | Same envelope as C08: `mcpServer/elicitation/request`, `_meta.codex_approval_kind=mcp_tool_call` + structured `tool_name=access_browser_origin` / `connector_id=browser-use` / `origin`; mode=form with empty schema | Same as C08: invisible to hook, card building only from the IPC snapshot | Same as C08: `thread-follower-submit-mcp-server-elicitation-response` | Wired in = same family as C08 (island card building + on-island Approve writeback, audited via the completion item anchor `action=accept`); `persist` is evidenced as the string `"always"` and the parser normalizes both forms of declaration (the island not showing always matches that); the tool name is not extracted, the message is shown directly as `.described` (structured `_meta` not used) |

Two reading conventions:

- **The same behavior may pass through hook and host request in turn** (C01–C04). When a hook returns a decision the approval ends directly; only without a stance does it enter auto review or a native user request. When wiring desktop requests, correlate the same item to avoid duplicate reminders, mechanism in the [approval chain](#how-approvals-pass-through-hook-and-host-c01c04).
- **Classify by business meaning, map by verified request content**. The same elicitation may ask for confirmation, ask to fill in information, or ask to sign in; inferring the mapping from the tool name or method name alone is error-prone.

## Messages and auxiliary events

These signals are used to recognize message meaning, reuse existing display, or end reminders; a single message alone cannot build a user input card.

| Event / signal | Meaning | Island handling |
|---|---|---|
| `SessionStart`, `UserPromptSubmit`, `Stop` | Session and turn lifecycle | Hook adapter builds session / turn observations |
| `PreToolUse`, `PostToolUse` | Tool call start / end | Tool activity display; tool activity itself still needs a concrete request to become a human approval |
| `SubagentStart`, `SubagentStop` | Subagent start/stop | Correlates subagent activity |
| `update_plan`, `turn/plan/updated` | Task list snapshot | Updates plan content; separate from C07 "request confirmation" |
| `send_message_to_user_async` | Async AgentMessage, no questions | May prompt attention; the message itself has no answerable request |
| `item/autoApprovalReview/started` / `completed` | Auto review in progress | Stays quiet during automatic handling, reminds when a user request appears |
| `serverRequest/resolved`; desktop snapshot request removal | Pending request cleared | Collapse the old reminder; do not infer approve or deny |
| `item/commandExecution/terminalInteraction` | Writing content to a terminal process | Part of command activity; not a computer-use permission event |
| Rollout `task_complete` carrying an `error` object | The source side judged the turn as failed (security policy termination, rate limit, stream disconnect) | The turn reduces to failed, and `error.message` goes into the completion card |
| Rollout `require_escalated` | Escalation intent declared by the tool | Keep the tool activity; the real approval arrives via C01–C04 |

## How approvals pass through Hook and host (C01–C04)

### Commands, patches and managed network access

```mermaid
flowchart TD
    A[Tool call] --> B[PreToolUse]
    B --> C{Permissions and execution policy}
    C -->|can execute directly| X[Execute tool]
    C -->|forbidden| D[Return denial]
    C -->|needs approval or strict auto review| H[PermissionRequest]
    N[Managed network access needs approval] --> H
    H -->|allow or deny| R[Use hook decision]
    H -->|no decision given| G{Does auto review take over}
    G -->|yes| V[Use auto review decision]
    G -->|no| U[Request user approval from the host]
    R --> E[Continue or deny per the decision]
    V --> E
    U --> E
    X -->|returns successfully| P[PostToolUse]
```

Network approval may appear during execution; the diagram shows the shared approval entry. Whether an ordinary tool call enters this entry is decided by permissions and policy. Strict auto review may also send an operation that could have been executed directly into review.

After entering the public `request_approval` the order is **PermissionRequest → auto review or user**. When a hook has already allowed / denied, that decision is used; only without a decision does it go to the following flow. The user branch may also hit an approved cache within the session, so receiving a hook does not guarantee that a UI request will follow. For the call chain see [S1], [S2].

This explains why automatic approval hangs: if the Island waits for a human inside the hook, Codex has not yet run the later auto review. The current [BridgeIngress](../../../../Sources/SlashVibeApplication/AgentMonitoring/Ingress/AgentMonitorBridgeIngress.swift) filters approval observations by session surface (`SessionSurface`, decided when the rollout registers; `.gui` and `.unknown` cover all modes) and CLI auto mode, builds no card, registers no route, closes the connection and gives no decision; for the rule see [hook yield in design/reduction.md](reduction.md#hook-lane-yielding). An empty response means no decision, and Codex continues the following flow as undecided.

### Mapping rules

| Actual approval action | `tool_name` / content of `PermissionRequest` | Method when the host must respond |
|---|---|---|
| Run command | `Bash`, command and description | `item/commandExecution/requestApproval` |
| `apply_patch` file modification | `apply_patch`, patch content | `item/fileChange/requestApproval` |
| Managed network access | `Bash`, description contains `network-access <target>` | Same as command approval, with `networkApprovalContext` |
| `request_permissions` | The actual path bypasses this hook, see the next section | `item/permissions/requestApproval` |
| Built-in `request_user_input` | Has pre/post-tool hooks, outside the approval entry | `item/tool/requestUserInput` |

The mapping is completed by three explicit branches: the tool handler decides the call path; `ApprovalAction::permission_request_payload` builds the hook input; the app-server converts the internal `EventMsg` into protocol requests, and `common.rs` then defines the method names. See [S2], [S3], [S5] for the basis; the whole path cannot be inferred from the tool name or method name alone.

Hook names may also have compatibility aliases: the matcher of `apply_patch` accepts `Write` / `Edit`, while the actual payload still writes `apply_patch`, see [S6]. This is a script matching rule and does not turn a patch into another kind of approval.

Business effect and tool path should also be separated: writing a file through an ordinary shell script is usually still command execution; a network prompt reuses the command approval protocol, with `networkApprovalContext` indicating the access target.

### Exception for extra permission requests (C04)

`request_permissions` checks the policy first; `never` or a granular policy forbidding this kind of request directly returns an empty grant. When allowed to continue, `request_permissions_for_environment` **directly calls `request_guardian_approval`**; only when no auto review decision is obtained is `RequestPermissions` sent, which the app-server converts into `item/permissions/requestApproval`, see [S4], [S5].

This path has generic `PreToolUse` / `PostToolUse` after success, but bypasses the public `request_approval`, so this commit does not trigger `PermissionRequest`. Although the enum has a hook parameter conversion branch for `RequestPermissions`, the actual call entry still decides whether it runs.

The response contains the allowed permission subset `permissions` and the validity `scope` (`turn` / `session`). The current Island's binary approval submission cannot express the user independently choosing some permissions and a validity; before supporting it an adaptation rule or an additional business contract must be decided.

Local state (conclusion: ignore for now, reassess when encountered): the `request_permissions` tool is for requesting file / directory permissions at runtime, and the approval scope can be set persistent (no hand-editing of config), but it is an **experimental feature** -- feature status `request_permissions_tool under development false`, which must be enabled in the Codex experimental features panel and usually registers into the tool list only after a new session (when not enabled tool_search cannot find it, the model has no way to call it, and `item/permissions/requestApproval` does not appear). A "write outside the workspace" request is absorbed by the C01 command approval "Allow once" (native dialog + Island hook card appearing together), not taking this path. Under three gates -- policy check + guardian auto review + experimental switch -- the practical probability of this request is extremely low, so no pre-adaptation is done; the upstream experimental switch drifts with versions, so on reassessment first check the switch state at that time.

## Synchronous and asynchronous questions (C05–C06)

The chain of the built-in synchronous question has been confirmed by [S3], [S4], [S5]:

```text
Model calls request_user_input
  → PreToolUse
  → handler registers the pending question
  → EventMsg::RequestUserInput
  → app-server sends item/tool/requestUserInput
  → host returns answers
  → engine wakes the tool call waiting for the response
  → PostToolUse after successful return
```

`request_user_input` is the tool the model calls; `item/tool/requestUserInput` is the protocol request by which the engine asks the host for answers. The same interaction has different names at different boundaries. `PreToolUse` can inspect or rewrite the question input, and `PostToolUse` can observe the returned result; neither provides a native answers response channel for the current question.

**Synchronous means the tool call waits until the response is complete.** The handler of this submission sets Plan mode `is_blocking=true` and false for other available modes, and afterwards all wait on `rx_response`. `isBlocking` describes the host interaction requirement and should be understood separately from whether the tool returns immediately; the available modes and auto-end policy are also affected by configuration and the host.

`request_user_input_async` instead sends an AgentMessage carrying `delivery=async` and `questions`, delivered through the item start / complete events, then immediately returns `accepted=true`, see [S7]. What it waits for is a later steer, which is a different path from the pending request response of C05.

### Lifecycle and writeback contract of async questions (C06)

Confirmed jointly by upstream source, reverse engineering of the currently installed desktop version, and real-device sampling (GPT-6-Astra declares the model-catalog entry; GPT-5.6-Terra does not).

**Lifecycle.** The engine side is fire-and-forget: after the handler emits the message item it returns immediately, with no timeout, no pending registration and no cancel protocol (compare C05's `rx_response` wait). The lifetime of a question is derived only at the host layer: **answerable window = the turn containing the question is still `inProgress`**; when the turn ends unanswered it is void (the content remains as a history message and shows no unanswered state). The answered judgment is a pure function derived from item history: a later `steeringUserMessage` (must be `status=accepted`, rejected does not count) or `userMessage` containing the marker envelope with a matching `questionItemId` counts as answered, and for several the last by item order is taken; restart / reconnect rescanning recovers it. The tool description states explicitly that options are only suggestions, and the UI always allows free text -- the QuestionPrompt of the island card must not turn options into a closed single choice.

**Desktop interaction (checked against the current desktop code).** A group of questions is filled in one by one, and the current question can be skipped at any time with Skip; at the last question (skip or submit) the **answers already filled in** are submitted at once, and unfilled ones are not submitted -- the normal flow thus produces a partial submission. After the panel is closed, unanswered questions remain in the session UI and can be answered one by one separately (one answer message each); the panel tracks answered state per question, shows only unanswered or modified-answer questions, and closes when all have answers. **External writeback does not drive the panel**: per-question answered tracking only recognizes answers made by the panel itself -- after the island card steered back a byte-correct envelope, the model read the answer and the turn advanced normally, but the panel neither marked it answered nor collapsed, and still lingered after the turn ended. A lingering panel can be closed manually / skipped / left to auto-collapse after 30 seconds, none of which sends anything to the agent program; do not answer again in the panel (it would produce another answer message). Skipping itself sends nothing to the agent program. The panel has a 30-second auto-collapse countdown (evidenced in current desktop code, constant 3e4): at panel state creation `deadlineMs = now + 30s`, desktop-side interaction renews it (reset to now + 30s), and the user starting to edit the draft cancels it; when it reaches zero the panel collapses and a question-skipped telemetry is sent, **sending nothing to the agent program**. This deadline is not on any rollout/IPC channel, and after collapsing the question is still in the session UI and answerable one by one, with steer still submittable -- it is a UI device by which the desktop manages its own attention, not the question's validity period. The Island does not inherit it (the real validity = the turn is in progress; a deadline invisible to the island should not make it self-destroy the reminder).

**Availability threshold and coexistence.** Sync questions are by default Plan mode only (`allows_request_user_input` matches only Plan; the feature flag `DefaultModeRequestUserInput` can extend to Default). Async questions have **no mode validation** and only look at the model catalog declaration (new and old names `request_user_input_async` / `send_user_message_async`; measured: GPT-6-Astra declares it, GPT-5.6-Terra does not) -- that is, async questions are **opened tier by tier per model**, and in Plan mode both kinds of question can coexist; when a blocking request hangs, the model pauses and will not send new async questions, so the coexistence order is necessarily async first, blocking request after. Island ordering takes blocking first (derived by anchor type, without extending Domain).

**Writeback contract (external follower).** Minimum parameters of `thread-follower-steer-turn` (version 1):

```json
{
  "conversationId": "…",
  "input": [{ "type": "text", "text": "<marker envelope>", "text_elements": [] }],
  "restoreMessage": { "cwd": "…", "context": { "workspaceRoots": ["…"] } }
}
```

`restoreMessage` is required (when omitted it reports `Cannot read properties of undefined (reading 'cwd')`); other parameters such as `clientUserMessageId` can be omitted (the desktop generates them). When the turn is not `inProgress` the server rejects explicitly (`Cannot steer … because its active turn already ended`) -- this is the server-side signal of a writeback race, and the island side should still check the turn state itself before submitting. Marker envelope text (the desktop's answered detection matches it by full equality, and a format deviation leaves the desktop banner not dismissed and the reminder duplicated on both ends):

```text
<send_user_message_question_reply>
{"questionItemId":"[\"request_user_input_async\",\"<message itemId>\",<question index>]","question":"<question title>","answer":"<answer>"}
</send_user_message_question_reply>
```

`questionItemId` must be byte-for-byte equal to `JSON.stringify(["request_user_input_async", message itemId, question index])`; the payload is an array (≥1 item), and `question` is filled with the question title.

**On-disk shape.** The rollout question-emission triple: `function_call` (name=`request_user_input_async`, `call_id` is the message item id) → `AgentMessage` of `item_completed` (CamelCase, `delivery:"async"` + `questions`) → `function_call_output` (`{"accepted":true}`). The answer pair: `response_item` `message` (`role:"user"`, `input_text` is the envelope text) + `UserMessage` of `item_completed` (id=serverUserMessageId, linked by `client_id`). IPC communication content is camelCase (`agentMessage` / `steeringUserMessage`), the steering message status goes `pending → accepted`, and only `accepted` counts as answered. The rollout and IPC sides share the same source, with idempotency key = message item id + question index.

## Plan confirmation and special pickers (C07, C12)

**C07 plan confirmation (external writeback is unreachable).** The request is a state synthesized locally on the desktop -- id `implement-plan:<turnId>`, params carrying `planContent`, visible to external followers via the snapshot `requests[]`, but **there is no protocol-level response**: the desktop's "remove request" is just a local state change (item marked completed + filtered out of requests), and the app-server side has no pending request. The real action of clicking Yes on the desktop = locally removing the request + switching to default mode + submitting the synthesized message `PLEASE IMPLEMENT THIS PLAN:\n<full plan text>` via the composer (turnTrigger=`plan_implementation`, `collaborationMode` inlined in the turn/start params; the prefix constant and the `startsWith` checker live in the same desktop `plan-implementation-request` module, and if turns can be started externally in the future the message must use this prefix byte for byte); closing with Esc likewise switches to default and removes the request.

An external follower cannot replicate this flow. Probe triangulation: response-family methods are accepted by the desktop and executable (`submit-user-input` with a garbage id still returns `{ok:true}`, `steer-turn` is reachable and gets a semantic rejection), while the initiating-family `start-turn` / `update-thread-settings` always return `no-client-found`, with no difference across clientTypes; and at approval time the plan turn must already be over, so steer is unavailable too ("active turn already ended"). The `collaborationMode` shape of `turn/start` = `{mode:"plan"|"default", settings:{model, reasoning_effort, developer_instructions}}` (verified from open-source `config_types.rs`), left for retest after upstream opens it. The Island keeps a read-only plan card, and after desktop upgrades the acceptance surface is retested along the follower method family. The user manually switching Plan / execute mode is a session setting, a separate matter from this confirmation.

**C12 option picker.** The desktop handles `item/tool/requestOptionPicker`, and there are also dynamic tools such as `request_option_picker`, `request_onboarding_input` and `request_environment_input`. The desktop handling code is confirmed; whether the hook triggers and whether the follower snapshot is visible await sampling. Until sampling confirms, keep the status quo and do not treat these dynamic tools as user interactions based on tool names alone.

## Shape and writeback contract of MCP elicitation (C08–C11)

Three mutually consistent sources: the app.asar of the installed desktop version (main-process handling and UI factory), openai/codex source (`codex-mcp/src/elicitation.rs`, `McpServerElicitationRequestParams/Response` of `app-server-protocol`), and real-device evidence (a self-built stdio server `sv_elicitation_probe` triggering a form, one accept and one decline).

**Request shape (visible in snapshot `requests[]`).** method `mcpServer/elicitation/request`, params flat camelCase: `threadId` / `turnId` / `serverName` / `mode` / `message` / `requestedSchema` (JSON Schema) / `_meta` (optional). mode enum: `form` (custom form and tool approval), `url` (additionally `url` + `elicitationId`, the C10 reconciliation key), `openai/userVerification` (additionally `title` / `description` / `challenge`), `openai/form` and `openaiForm` (legacy). The desktop derives the kind from params: `_meta.codex_approval_kind=mcp_tool_call` → tool approval (empty schema pure confirmation, message is `Allow … to run tool …?`, persist options in `_meta.persist`); a form without the marker → form; `url` → connectorAuth (only codex_apps + domain allowlist) or urlAction; userVerification / browserAuth are each independent.

**Writeback envelope (isomorphic to C05).** `thread-follower-submit-mcp-server-elicitation-response`: `{conversationId, requestId, response}`, with the requestId type copied from the snapshot. The response has three fields: `action` (only `accept` / `decline` / `cancel`), `content`, `_meta`. On accept content is a value object filled per `requestedSchema.properties`, and for decline / cancel it is always null; **the owner does not validate that content conforms to the schema, and obeying the schema is the submitter's responsibility**. "Skip" on the desktop form panel sends `decline` (verified in server-side logs). The "this session / always allow" of approval kinds is encoded in `response._meta.persist` (`session` / `always`). Evidenced latency: 13ms after submit it reaches the MCP server; `{ok:true}` only means dispatched, and landing is still judged by the snapshot requests disappearing + the tool result (same pitfall as C05).

**Processing order after the desktop accepts (verified in asar main process).** (1) userVerification + accept is **silently dropped** (no error, not dispatched; its normal completion goes through the host's native verification flow, not the app-server response); (2) the pre-accept security check constrains only the `sites.execute_database_*` tool family of codex_apps (when `executionBound`, response._meta.persist must be omitted), and third-party servers always pass; (3) the connectorAuth equivalent request family (same connector + link + scopes) is answered together; (4) `dispatchAppServerResponse` delivers to the engine and writes the completion item. With multiple windows, when the session owner is another, it is forwarded to ownerClientId; when an external follower submits, this machine is the desktop owner, which does not affect delivery of the submission (evidence consistent with C05).

**Completion audit anchor.** turn items append `{id:"mcp-server-elicitation-<requestId>", type:"mcpServerElicitation", requestId, turnId, params, completed:true, action}` -- the final action can be read directly from the item (two evidenced: tool approval `action:"accept"`, form likewise); the item of userVerification blanks `challenge`.

**Engine-side policy for handing to the host (decides which elicitations reach the host).** A custom stdio server (local config) has a default permission profile, and `elicitation/create` passes in order: full-access auto-reject switch → tool_suggestion rejected directly → strict auto review (Guardian review) → **an empty-schema pure confirmation is automatically Accepted `{}` in the auto-approve tier without being handed to the host** → policy check (Never / Granular without mcp_elicitations enabled rejects, OnRequest / UnlessTrusted pass) → auto_review reviews first (human-review tier does not block) → handed to the host. userVerification also requires the server to declare the OpenAI extension, otherwise the engine Cancels directly. Headless (`codex exec`) cannot be used for evidence: MCP tool approval is forcibly rejected as Never (the `-c` override is ineffective), and exec always auto-Cancels elicitations.

**Three consequences for SlashVibe.** (1) The card-building data source is only the IPC snapshot `requests[]` -- the engine rollout does not record elicitation and the hook cannot see it, unlike C05 (card buildable from rollout), with no fallback while the snapshot is disconnected; (2) the desktop MCP tool approval of C08 and the C09 form share the same envelope and writeback method, so one lane covers both families at once, differing only in kind (distinguished by the `_meta.codex_approval_kind` marker and mode); (3) the Domain mapping is still a gap: a form can land as question, a tool approval as approval, and url / userVerification need an "external handling reminder" type (shared with C10 / C11); this involves a Domain shape change, so change SlashVibeDomain directly with behavior tests.

**Island design stance.**

- **Tool approval card (mcpToolCall) answered directly on the island**: primary actions "Allow once + Deny", secondary "Allow for this conversation" (session), with no explanatory copy; **"Always allow" (always) is not shown on the island** -- that tier writes config.toml, a cross-session persistent authorization whose risk exceeds what a floating-window interaction should bear, and users can choose it on the desktop native card when needed; the island renders dynamically per the `_meta.persist` array and filters out always (upstream limits it to the two enums session / always, at most two items).
- **Three-tier semantics (verified in engine source)**: allow once = no memory; session = write session memory; always = write config.toml `approval_mode="approve"` (cross-session persistent, degrading to session memory on failure).
- **A form with fields (formElicitation) is not rendered on the island**, and jumps to the main window to fill in: it is low frequency, and the desktop itself supports only ≤6 fields and a fixed type allowlist, showing "can't be shown yet" beyond the limit -- the island does not promise to render arbitrary JSON Schema. **Decline / cancel stay one tap on the island** (the writeback contract is naturally layered: rejecting needs no schema knowledge, and content is always null).
- **Escalation boundary with C01**: the execpolicy amendment of command approval is a rule object and is not wired (existing decision); MCP's tier is a standard enum writeback (`_meta.persist`) and can be wired. The rule of thumb is "rule objects are not wired, enum tiers can be".
- A form that jumps to fill in, C10 open link and C11 go-verify-in-the-original-app are all "handle it elsewhere" from the user's view, and are unified when designing the "external handling reminder" type; persist is an enum attribute of the approval decision, not a new input type. The url destination is not modeled: the whole C10 family builds no card, and it will be added per the evidenced shape at wiring time.
- **Persist tier semantics (evidenced on a real device)**: accept + `_meta.persist:"session"` exempts the next call in the same session from approval (no config write); accept + `"always"` makes config.toml write `tools.<tool>.approval_mode="approve"` (cross-session persistent). The `content` of an approval card accept is `{}`.

## Cross-channel correlation and response

| Boundary | Minimum correlation info | Current rule |
|---|---|---|
| Tool hook → approval hook | session, turn, tool name and operation content | PreToolUse has `tool_use_id`; PermissionRequest lacks this key, matched by the binder, with details per design |
| Rollout → Domain question | `call_id`, each question `id` | `call_id` anchors the activity, and each question `id` is used as the questionKey |
| Desktop snapshot → response route | `conversationId`, request `id`, question ID set | A route is registered only when equal to the question ID set of an existing question of that session |
| User answer → desktop | `conversationId`, `requestId`, `response.answers` | Via `thread-follower-submit-user-input`; the request ID keeps its original string or integer type |
| Native approval → Domain | conversation, turn, typed request ID, tool `itemId` | Request key and tool key are independent, and one tool may have multiple approvals |
| Approval decision → desktop | Current owner, `conversationId`, `requestId`, `decision` | Via `thread-follower-command|file-approval-decision`, using `accept` / `decline`, with submission scope limited to a single decision |
| Async question answer → desktop | `conversationId`, question identity JSON, answer text, `restoreMessage` (cwd + workspaceRoots) | Injects the marker envelope via `thread-follower-steer-turn`; the turn must still be `inProgress`; answered is judged by the envelope message appearing in items (optimistic card retirement + turn terminal state fallback) |

The `itemId` / tool `call_id` of a public app-server request, the JSON-RPC request `id` and the single-question `id` each have their own purpose. The answer shape is `answers: {questionID: {answers: [option text or free text]}}`, with the request ID taken from the pending desktop request.

Upstream `item/...` methods describe the protocol between the engine and the host, and desktop follower methods describe the protocol between external clients and the host. Wiring a running desktop task requires verifying the latter; standalone CLI sessions currently cannot reuse the desktop follower response.

## Exceptions and current constraints

- Observing `PreToolUse` only builds tool activity; question cards are produced by rollout parsing. The source having hook capability and the project having wired in answering are two different things.
- When a rollout question cannot be matched to an IPC request it stays `sourceOnly`; a connection reset revokes the route and allows re-pairing. A failed submission stays pending and cannot be treated as handled by the user.
- A sync question ends with the tool output of a known `call_id`; a desktop approval ends with removal from a complete or continuously rebuilt pending list. A request disappearing only proves it has been handled or cleared by the source, and approve or deny cannot be inferred. RPC success only means delivery.
- Hook approvals of GUI surfaces (including undecided unknown) always yield, and the card is built from the native request; ordinary command and network approvals are distinguished by independent native request IDs and not merged by command text. A disconnect / patch gap only revokes capability, and re-follow restores sync; when the submission result is unknown it stays pending and is not resent.
- MCP tool permission, MCP elicitation, async messages and desktop plan confirmation have their own paths (catalog C06–C13). The sync question conclusion applies only to built-in tools; before generalizing to all callers carrying `requestUserInput`, check first.
- The elicitation (C08–C11) card-building data source is only the IPC snapshot `requests[]`: the engine rollout does not serialize elicitation events, the hook cannot see them, and there is no offline fallback while the snapshot is disconnected; for the writeback contract and the host handoff policy see the [elicitation section](#shape-and-writeback-contract-of-mcp-elicitation-c08c11).
- **The same thread may open a new rollout file (resume/continue)**: when the Codex desktop continues a session it opens a new `<thread>_<run>.jsonl` (with a suffix) and the old file stops being written. The ingress must switch the tail of an already tracked session to the newer file at rescan, otherwise rollout content (including async questions) is never read and the session is fed only by the hook channel (regression: `CodexRolloutIngressDiscoveryTests.resumeSwitchesTailToNewerFileForSameThread`).
- Async questions (C06) do not block the turn: answering does not interrupt ongoing work, and after the steer the model continues as usual; the answer must be submitted with the marker envelope, plain text can be read by the model but the desktop's answered detection does not recognize it. The writeback implementation must check before submission that the turn is still `inProgress`, and use optimistic card retirement on submit + turn terminal state fallback instead of reconciliation.
- **Since 0.158 code-mode the command end in rollout is defined by `item_completed` tool-family items**: the model-level `custom_tool_call`/`custom_tool_call_output` only describe a JS package (containing any number of `exec_command`), and the only end records of a command are the `item_completed` `CommandExecution`/`FileChange`/`McpToolCall`/`Extension` items (id = inner `exec-<uuid>`, in the same namespace as the hook `PreToolUse.tool_use_id`). Consuming these items is what closes the tool row built by the hook (missing this consumption leaves ACTIVE tool rows lingering on a DONE card; a command rejected by the sandbox does not even leave an item, and that row still has no terminal signal). In the 0.149–0.157 era the items are redundant with the model-level pair for the same id and can be safely ignored.
- For the upstream call chain check the open-source implementation first; for desktop snapshot visibility, private follower methods and installed-version differences, check the desktop implementation and sample. Method-name leads in old reverse-engineering records must be verified together with the current request and response.

## Verification basis

The following source is pinned to the same commit. On upgrade re-verify along the call entry, then verify the target host; type definitions or schemas only prove data shapes.

- [S1] [Tool execution policy and approval entry](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/orchestrator.rs#L175): Skip, Forbidden, NeedsApproval and strict auto review.
- [S2] [Approval action mapping and ruling order](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/approvals.rs#L166): `permission_request_payload`, `request_approval`, `request_user_approval`.
- [S3] [Generic tool hook](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/registry.rs#L98) and [sync question handler](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/handlers/request_user_input.rs#L80).
- [S4] [Session entry for permission requests and sync questions](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/session/mod.rs#L3010): direct auto review, pending requests and waiting for the response.
- [S5] [app-server event conversion](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/app-server/src/bespoke_event_handling.rs#L638) and [protocol method names](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/app-server-protocol/src/protocol/common.rs#L1758).
- [S6] [Hook names and matcher compatibility aliases](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/hook_names.rs#L28).
- [S7] [Async question handler](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/handlers/request_user_input_async.rs#L119).
- [Official App-server docs](https://developers.openai.com/codex/app-server#approvals): request parameters, responses and lifecycle; this web page updates with upstream.
- C07 conclusion basis: the triangulation of `start-turn` / `update-thread-settings` no-client-found, `steer-turn` semantic rejection and `submit-user-input` ok:true (including the clientType comparison); the desktop flow was statically gathered from the installed app.asar (the plan approval component of `pending-request-item-panel-*.js`, the prefix constant of `plan-implementation-request-0cd55f1ae7b1.js`, the method dispatch of the follower dispatcher); the `collaborationMode` type is taken from the open-source `protocol/src/config_types.rs` (same commit as above).
- C06 writeback basis: one partial submission (2/3) and one full coverage submission (3/3) on the island, with the writeback envelope byte-for-byte isomorphic to the envelope the desktop panel itself produces; the marker envelope and steer parameters were extracted from the installed app.asar (`app-initial-a498f911edeb.js` / `main-DUHZj4_w.js`).
- MCP elicitation basis: the desktop's elicitation handling in app.asar cross-checked against the openai/codex source `codex-mcp/src/elicitation.rs`, `app-server-protocol/src/protocol/v2/mcp.rs` and `exec/src/lib.rs`; real-device evidence from a self-built stdio MCP server (`sv_elicitation_probe`) with accept and decline both observed end to end.
- Project implementation: [Hook adapter](../../../../Sources/SlashVibeInfrastructure/AgentMonitoring/Providers/Codex/CodexObservationAdapter.swift), [Rollout parser](../../../../Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Codex/CodexRolloutParser.swift), [IPC parser](../../../../Sources/SlashVibeInfrastructure/AgentMonitoring/IPC/CodexIPCSnapshotParser.swift).

## Related

- Authority: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/overview]]
- Related: [[modules/AgentMonitoring/providers]]
