# Codex external contracts: monitoring points and response paths

A single user interaction can leave a tool call, a hook, a host request and a session record behind at the same time. SlashVibe reads them from four entry points and correlates them into one pending item.

This document holds the Codex-side facts: what Codex emits, under which name, and which method answers it. SlashVibe's reading and response rules are in [codex.md](codex.md); what each surface offers is in the [support status](../../support-status.md#capability-by-agent). A row is cited by its behavior name.

## Evidence

The Codex open-source baseline for the citations is commit [`7498521`](https://github.com/openai/codex/tree/7498521d288b9b3b96ffba4eedf089d8d6e06a84); the links under [Verification basis](#verification-basis) are pinned to it. A fact is of one of three kinds: **upstream source confirmed** (the execution path at that commit), **project implementation** (SlashVibe has the parsing or the response code) and **end-to-end verification** (the operation succeeded on the named host).

### What each of the four entry points provides

| Entry | Who produces, who receives | SlashVibe's use | Response capability |
|---|---|---|---|
| Hook | Codex calls a local script from the config | Session, turn, tool and subagent events | For GUI surfaces (including undecided) an approval always yields; for the CLI in manual mode `PermissionRequest` waits for a decision |
| Rollout | The engine writes the session JSONL, SlashVibe reads it | Activity, questions, plans and approval tier | Content and correlation keys only; the file has no response handle |
| App-server protocol | The engine sends requests and notifications over the host connection | The meaning of `item/...` events | The host can answer; SlashVibe connects indirectly through the desktop IPC |
| Desktop IPC | The desktop host sends session snapshots and patches to followers | Pending requests, and their removal | Sync questions and command / file approvals go through separate follower methods |

Processes, GUI lists and file-holding relationships decide whether a session is present (see [Perception](codex.md#perception)); they are handled apart from "needs user input". `HookConfigInstaller` installs eight hook events, and only `PermissionRequest` waits for a decision.

The approval subscription is independent of the question subscription. `CodexIPCApprovalIngress` holds a follow for Codex sessions that still have an active turn, shares the IPC client with the question lane, and releases its subscription separately. Quota reading goes through an independent app-server channel.

## Monitoring point catalog

`item/...` and `mcpServer/...` are the public protocol names between the engine and the host. Desktop responses go through the private `thread-follower-*` methods. The two are different boundaries, and their method names are not interchangeable.

| Behavior | Domain kind | Event / data | Hook | Response path | Status |
|---|---|---|---|---|---|
| Command execution approval | `.approval` | `item/commandExecution/requestApproval` | When approval is needed, `PermissionRequest` runs first | GUI: `thread-follower-command-approval-decision`; CLI manual: hook stdout | Integrated: GUI native card and write-back, hook yields; CLI manual hook card |
| File modification approval | `.approval` | `item/fileChange/requestApproval` | Same as command approval (`apply_patch`) | GUI: `thread-follower-file-approval-decision` | Same as command approval |
| Network destination approval | `.approval` | The command method with `networkApprovalContext` | May enter `PermissionRequest` | Same as command approval; the card shows the target host | Integrated, same path as command approval |
| Extra directory or network permission grant | `.approval` cannot express a subset and a validity | `item/permissions/requestApproval` | Bypasses `PermissionRequest` (see the [exception](#exception-for-extra-permission-requests)) | `thread-follower-permissions-request-approval-response` | Not integrated; no sample seen. The trigger tool `request_permissions` is an experimental switch that is off by default |
| Synchronous question | `.question` | `request_user_input` → `item/tool/requestUserInput` | Has Pre / PostToolUse; the answer does not go through `PermissionRequest` | `thread-follower-submit-user-input` | Integrated: rollout card and IPC write-back; CLI read-only |
| Asynchronous question | `.question` (message anchor) | `request_user_input_async` → async `AgentMessage` | A separate channel | `thread-follower-steer-turn` with the marker envelope | Integrated: rollout card and steer write-back; CLI read-only. Its response cannot reuse the synchronous one |
| Plan confirmation | `.planApproval` | Desktop `item/plan/requestImplementation`, synthesized locally; rollout `<proposed_plan>` | A desktop-synthesized request, outside the tool-approval hook | None: approval is a desktop-internal action | Read-only card. It is not Claude's `ExitPlanMode` and is not answerable like an approval |
| MCP tool approval | `.approval` | `mcpServer/elicitation/request` with `_meta.codex_approval_kind=mcp_tool_call` | Upstream has a `McpToolCall` → `PermissionRequest` branch that does not cover every MCP confirmation | The MCP elicitation method | Integrated, same lane as the MCP form |
| MCP form or confirmation | `.userAction` to the main window | `mcpServer/elicitation/request`, `mode=form` | Outside `PermissionRequest` | `thread-follower-submit-mcp-server-elicitation-response` | Integrated: decline or cancel on the island; the form is filled in on the desktop. The card is built only from the IPC snapshot, because the rollout does not record elicitation and the hook cannot see it |
| MCP login link authorization | Not modeled | The same request, `mode=url` (`url`, `elicitationId`) | Same as the MCP form | Open the link | Not integrated: no card; the parser records an ignore reason |
| Identity verification reminder | `.userAction` to the native app | The same request, `mode=openai/userVerification` | No confirmed hook entry | The app's own verification flow; the owner drops an external accept | Integrated as a `.dismissOnly` reminder card from the IPC snapshot |
| Option picker | Not modeled | `item/tool/requestOptionPicker`; tools `request_option_picker` and similar | Unverified | Native has a dedicated reply | Not integrated: the trigger conditions and the snapshot visibility are unsampled |
| Computer-use origin approval | `.approval` | The MCP tool approval envelope with `tool_name=access_browser_origin`, `connector_id=browser-use`, `origin` | Invisible to the hook | Same as MCP tool approval | Integrated, same family as MCP tool approval. The tool name is not extracted; the message is shown as written |

Two reading conventions:

- **The same behavior may pass through hook and host request in turn** (the four approval rows). When a hook returns a decision the approval ends; only without a stance does it enter auto review or a native user request (see [How approvals pass through hook and host](#how-approvals-pass-through-hook-and-host)).
- **Classify by business meaning, map by verified request content.** The same elicitation may ask for confirmation, for information or for a sign-in; the tool name or the method name alone is not enough.

## Messages and auxiliary events

These signals are recognized by their meaning. A message alone builds no user input card.

| Event / signal | Meaning | SlashVibe's handling |
|---|---|---|
| `SessionStart`, `UserPromptSubmit`, `Stop` | Session and turn lifecycle | The hook adapter builds session and turn observations |
| `PreToolUse`, `PostToolUse` | Tool call start and end | Tool activity; an approval needs a concrete request |
| `SubagentStart`, `SubagentStop` | Subagent start and stop | Subagent activity |
| `update_plan` | Task list snapshot | To-do list; separate from plan confirmation |
| An async `AgentMessage` without questions | A message to the user | Turn progress; no reminder |
| Desktop snapshot request removal | Pending request cleared | Closes the reminder; no approve or deny is inferred |
| Rollout `task_complete` with an `error` object | The source judged the turn failed (security policy, rate limit, stream disconnect) | The turn reduces to failed and `error.message` goes into the completion card |
| Rollout `require_escalated` | Escalation intent declared by the tool | Tool activity only; the real approval arrives through a catalog row |

## How approvals pass through hook and host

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

After entering the public `request_approval` the order is **PermissionRequest → auto review or user**. When a hook has already allowed or denied, that decision is used; only without a decision does it go on to the following flow. The user branch may also hit an approved cache within the session, so receiving a hook does not guarantee that a UI request will follow ([S1], [S2]).

This explains why automatic approval hangs: if the island waits for a human inside the hook, Codex has not yet run the later auto review. `AgentMonitorBridgeIngress` therefore yields an approval for GUI surfaces and for the CLI in auto mode: it builds no card, registers no route, releases the connection and gives no decision (see [hook lane yielding](../reduction.md#hook-lane-yielding)). An empty response means no decision, and Codex continues undecided.

### Mapping rules

| Approval action | `tool_name` / content of `PermissionRequest` | Method when the host must respond |
|---|---|---|
| Run command | `Bash`, command and description | `item/commandExecution/requestApproval` |
| `apply_patch` file modification | `apply_patch`, patch content | `item/fileChange/requestApproval` |
| Managed network access | `Bash`, description contains `network-access <target>` | Same as command approval, with `networkApprovalContext` |
| `request_permissions` | Bypasses this hook, see the exception below | `item/permissions/requestApproval` |
| Built-in `request_user_input` | Has pre and post tool hooks, outside the approval entry | `item/tool/requestUserInput` |

The mapping is made by three explicit branches: the tool handler decides the call path, `ApprovalAction::permission_request_payload` builds the hook input, and the app-server converts the internal `EventMsg` into protocol requests with the method names of `common.rs` ([S2], [S3], [S5]). The whole path cannot be inferred from the tool name or the method name alone.

Hook names have compatibility aliases: the matcher of `apply_patch` also accepts `Write` and `Edit`, while the payload still says `apply_patch` ([S6]). This is a script matching rule and does not turn a patch into another kind of approval.

Business effect and tool path are separate: writing a file through an ordinary shell script is command execution, and a network prompt reuses the command approval protocol with `networkApprovalContext`.

### Exception for extra permission requests

`request_permissions` checks the policy first; `never` or a granular policy that forbids this kind of request returns an empty grant at once. When allowed, `request_permissions_for_environment` calls `request_guardian_approval` directly, and only when no auto review decision is obtained is `RequestPermissions` sent, which the app-server converts into `item/permissions/requestApproval` ([S4], [S5]).

This path has the generic `PreToolUse` / `PostToolUse` after success but bypasses the public `request_approval`, so it does not trigger `PermissionRequest` at this commit.

The response carries the allowed permission subset `permissions` and the validity `scope` (`turn` or `session`). SlashVibe's binary approval cannot express a subset with a validity, and `request_permissions` is an experimental feature that is off by default, so SlashVibe builds no card for it.

## Synchronous and asynchronous questions

The chain of the built-in synchronous question ([S3], [S4], [S5]):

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

`request_user_input` is the tool the model calls; `item/tool/requestUserInput` is the protocol request by which the engine asks the host for answers. `PreToolUse` can inspect or rewrite the question input and `PostToolUse` can observe the returned result; neither carries the answers back.

**Synchronous means the tool call waits until the response is complete.** The handler sets `is_blocking=true` in Plan mode and false in the other available modes, and then waits on `rx_response`.

`request_user_input_async` instead sends an `AgentMessage` carrying `delivery=async` and `questions`, delivered through the item start and complete events, and returns `accepted=true` at once ([S7]). It waits for a later steer, which is a different path from the pending-request response.

### Lifecycle and write-back of the async question

Confirmed jointly by upstream source, the installed desktop version and device sampling.

**Lifecycle.** The engine side is fire-and-forget: after the handler emits the message item it returns, with no timeout, no pending registration and no cancel protocol. The lifetime is derived only at the host layer: **answerable window = the turn containing the question is still `inProgress`**; when the turn ends unanswered it is void. The answered judgment is derived from item history: a later `steeringUserMessage` (it must be `status=accepted`) or `userMessage` containing the marker envelope with a matching `questionItemId` counts as answered. The tool description says that options are only suggestions, and free text is always allowed, so the island card must not turn options into a closed choice.

**Desktop panel.** The panel tracks answered state per question and recognizes only answers made by the panel itself: after an external steer the model reads the answer and the turn advances, but the panel neither marks it answered nor collapses. Its 30-second auto-collapse is a UI device that sends nothing to the engine; it is not on any rollout or IPC channel and is not the question's validity period. The island does not inherit it.

**Availability.** Sync questions are by default Plan mode only (the feature flag `DefaultModeRequestUserInput` can extend them to Default). Async questions have no mode validation and depend only on the model catalog declaring the tool. When a blocking request hangs, the model pauses and sends no new async question, so the two coexist as async first, blocking request after.

**Write-back contract.** Minimum parameters of `thread-follower-steer-turn` (version 1):

```json
{
  "conversationId": "…",
  "input": [{ "type": "text", "text": "<marker envelope>", "text_elements": [] }],
  "restoreMessage": { "cwd": "…", "context": { "workspaceRoots": ["…"] } }
}
```

`restoreMessage` is required; other parameters such as `clientUserMessageId` are generated by the desktop. When the turn is not `inProgress` the server rejects explicitly (`Cannot steer … because its active turn already ended`). Marker envelope text, which the desktop's answered detection matches in full:

```text
<send_user_message_question_reply>
{"questionItemId":"[\"request_user_input_async\",\"<message itemId>\",<question index>]","question":"<question title>","answer":"<answer>"}
</send_user_message_question_reply>
```

`questionItemId` equals `JSON.stringify(["request_user_input_async", message itemId, question index])` byte for byte; the payload is an array of at least one item.

**On-disk shape.** The rollout question-emission triple: `function_call` (name `request_user_input_async`, `call_id` is the message item id) → `AgentMessage` of `item_completed` (`delivery:"async"` + `questions`) → `function_call_output` (`{"accepted":true}`). The answer pair: `response_item` `message` (`role:"user"`, `input_text` is the envelope text) + `UserMessage` of `item_completed`, linked by `client_id`. Only an `accepted` steering message counts as answered. The idempotency key is the message item id plus the question index.

## Plan confirmation and the option picker

**Plan confirmation has no external response.** The request is synthesized locally on the desktop (id `implement-plan:<turnId>`, params with `planContent`) and is visible to followers in the snapshot `requests[]`, but there is no protocol-level response: removing the request is a local state change, and the app-server has no pending request. Clicking Yes on the desktop removes the request, switches to default mode and submits the synthesized message `PLEASE IMPLEMENT THIS PLAN:\n<full plan text>` through the composer. An external follower cannot replicate this: the initiating methods `start-turn` and `update-thread-settings` return `no-client-found` for every client type, and at approval time the plan turn is already over, so a steer is rejected as well. SlashVibe therefore shows a read-only plan card.

**Option picker.** The desktop handles `item/tool/requestOptionPicker`, and there are dynamic tools such as `request_option_picker`, `request_onboarding_input` and `request_environment_input`. Whether the hook triggers and whether the follower snapshot shows the request are unsampled, so SlashVibe does not treat these tools as user interactions.

## MCP elicitation

Three sources agree: the `app.asar` of the installed desktop version, the openai/codex source (`codex-mcp/src/elicitation.rs` and the `app-server-protocol` types) and a device run with a self-built stdio server (`sv_elicitation_probe`).

**Request shape (in the snapshot `requests[]`).** Method `mcpServer/elicitation/request` with flat camelCase params: `threadId`, `turnId`, `serverName`, `mode`, `message`, `requestedSchema` (JSON Schema) and the optional `_meta`. Modes: `form` (custom form and tool approval), `url` (with `url` and `elicitationId`), `openai/userVerification` (with `title`, `description`, `challenge`), plus the legacy `openai/form` and `openaiForm`. The desktop derives the kind from the params: `_meta.codex_approval_kind=mcp_tool_call` is a tool approval (an empty schema, a pure confirmation, with the persist options in `_meta.persist`); a form without the marker is a form; `url` is a connector authorization or a URL action.

**Write-back envelope.** `thread-follower-submit-mcp-server-elicitation-response`: `{conversationId, requestId, response}`, with the requestId type copied from the snapshot. The response has `action` (`accept`, `decline` or `cancel`), `content` and `_meta`. On accept, `content` is a value object filled per `requestedSchema.properties`; on decline or cancel it is null. The owner does not validate `content` against the schema. "Skip" on the desktop form sends `decline`. The "this session / always allow" of approvals is `response._meta.persist` (`session` or `always`). `{ok:true}` means dispatched only; landing is judged by the request disappearing from the snapshot and by the tool result.

**Processing order in the desktop (from `app.asar`).** (1) A `userVerification` accept is dropped silently; its normal completion goes through the host's native verification flow. (2) The security check before accept constrains only the `sites.execute_database_*` tool family of codex_apps; third-party servers always pass. (3) An equivalent connector authorization (same connector, link and scopes) is answered together. (4) The response is dispatched to the engine and a completion item is written.

**Engine-side policy.** For a custom stdio server, `elicitation/create` passes in order: the full-access auto-reject switch → a rejected `tool_suggestion` → strict auto review → an empty-schema pure confirmation is accepted automatically in the auto-approve tier → the policy check (`Never`, or `Granular` without `mcp_elicitations`, rejects; `OnRequest` and `UnlessTrusted` pass) → `auto_review` → handed to the host. `userVerification` also requires the server to declare the OpenAI extension. Headless `codex exec` cannot be used as evidence: MCP tool approval is rejected as `Never` and elicitation is always cancelled.

**Consequences for SlashVibe.**

- The card is built only from the IPC snapshot `requests[]`: the engine rollout does not record elicitation and the hook cannot see it. There is no offline source while the snapshot is disconnected.
- The MCP tool approval and the MCP form share one envelope and one write-back method, so one lane covers both; the kind comes from `_meta.codex_approval_kind` and `mode`.
- SlashVibe maps `mcp_tool_call` to `.approval`, `form` to `.userAction` to the main window and `openai/userVerification` to `.userAction` to the native app. `url` builds no card.
- Of the persist tiers, SlashVibe offers only `session`. `always` writes `approval_mode="approve"` into `config.toml`, a cross-session authorization, and the parser drops it.
- The card closes when the request disappears from the snapshot. SlashVibe reads no completion item for it.

## Cross-channel correlation and response

| Boundary | Minimum correlation info | Rule |
|---|---|---|
| Tool hook → approval hook | Session, turn, tool name and operation content | `PreToolUse` has `tool_use_id`; `PermissionRequest` does not, so the binder matches the two |
| Rollout → Domain question | `call_id`, each question `id` | `call_id` anchors the activity; each question `id` is the question key |
| Desktop snapshot → response route | `conversationId`, request `id`, question id set | A route is registered only when the set equals the question keys of an existing question |
| User answer → desktop | `conversationId`, `requestId`, `response.answers` | `thread-follower-submit-user-input`; the request id keeps its string or integer type |
| Native approval → Domain | Conversation, turn, typed request id, tool `itemId` | Request key and tool key are independent; one tool may have several approvals |
| Approval decision → desktop | Owner, `conversationId`, `requestId`, `decision` | `thread-follower-command` or `file-approval-decision`, with `accept` or `decline`; one decision per submission |
| Async answer → desktop | `conversationId`, the question identity JSON, the answer text, `restoreMessage` | The marker envelope through `thread-follower-steer-turn`; answered is judged by the envelope message appearing in items |

The `itemId` of a public app-server request, the JSON-RPC request `id` and the single-question `id` each have their own purpose. The answer shape is `answers: {questionID: {answers: [option text or free text]}}`, with the request id taken from the pending desktop request.

Upstream `item/...` methods describe the protocol between the engine and the host; desktop follower methods describe the protocol between external clients and the host. A running desktop task needs the latter; a standalone CLI session cannot use the desktop follower response.

## Exceptions and current constraints

- Observing `PreToolUse` builds tool activity only; question cards come from rollout parsing. A hook capability in the source is not an answer path in SlashVibe.
- When a rollout question matches no IPC request it stays `sourceOnly`. A connection reset revokes the route and allows a new pairing. A failed submission stays pending.
- A sync question ends with the tool output of a known `call_id`; a desktop approval ends with removal from a complete or continuously rebuilt pending list. A request disappearing proves only that it was handled or cleared; approve or deny cannot be inferred.
- Hook approvals of GUI surfaces (including undecided) always yield, and the card is built from the native request. Ordinary command and network approvals have independent native request ids and are not merged by command text.
- The sync question conclusion applies to built-in tools only; it is not generalized to every caller that carries `requestUserInput`.
- **The same thread may open a new rollout file.** When the desktop continues a session it opens a new `<thread>_<run>.jsonl` and the old file stops being written. The ingress switches the tail of the tracked session to the newer file; otherwise rollout content, including async questions, is never read.
- Async questions do not block the turn. SlashVibe does not check the turn state before a steer: the server rejects a steer for an ended turn, and a turn's terminal state closes its pending questions.
- **Since 0.158 code-mode, a command ends in the rollout with an `item_completed` tool-family item.** The model-level `custom_tool_call` / `custom_tool_call_output` describe a JS package with any number of `exec_command` calls; the only end records are the `item_completed` `CommandExecution`, `FileChange`, `McpToolCall` and `Extension` items, whose id is in the same namespace as the hook `PreToolUse.tool_use_id`. Consuming these items is what closes the tool row the hook built. A command rejected by the sandbox leaves no item, so that row has no terminal signal. Before 0.158 the items are redundant with the model-level pair.

## Verification basis

On a Codex upgrade, re-verify along the call entry, then on the target host. Type definitions and schemas prove data shapes only.

- [S1] [Tool execution policy and approval entry](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/orchestrator.rs#L175)
- [S2] [Approval action mapping and ruling order](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/approvals.rs#L166)
- [S3] [Generic tool hook](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/registry.rs#L98) and [sync question handler](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/handlers/request_user_input.rs#L80)
- [S4] [Session entry for permission requests and sync questions](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/session/mod.rs#L3010)
- [S5] [app-server event conversion](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/app-server/src/bespoke_event_handling.rs#L638) and [protocol method names](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/app-server-protocol/src/protocol/common.rs#L1758)
- [S6] [Hook names and matcher aliases](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/hook_names.rs#L28)
- [S7] [Async question handler](https://github.com/openai/codex/blob/7498521d288b9b3b96ffba4eedf089d8d6e06a84/codex-rs/core/src/tools/handlers/request_user_input_async.rs#L119)
- [Official app-server docs](https://developers.openai.com/codex/app-server#approvals): request parameters, responses and lifecycle; the page follows upstream.
- Desktop behavior: the installed `app.asar` (the plan approval component of `pending-request-item-panel-*.js`, `plan-implementation-request-0cd55f1ae7b1.js`, `app-initial-a498f911edeb.js`, `main-DUHZj4_w.js`).
- Device evidence: one partial (2/3) and one full (3/3) island submission of an async question; MCP elicitation accept and decline through `sv_elicitation_probe`.
- Project implementation: [Hook adapter](../../../../../Sources/SlashVibeInfrastructure/AgentMonitoring/Providers/Codex/CodexObservationAdapter.swift), [Rollout parser](../../../../../Sources/SlashVibeInfrastructure/AgentMonitoring/ReadLayer/Codex/CodexRolloutParser.swift), [IPC parser](../../../../../Sources/SlashVibeInfrastructure/AgentMonitoring/IPC/CodexIPCSnapshotParser.swift).

## Related

- Authority: [[modules/AgentMonitoring/design]]
- Related: [[modules/AgentMonitoring/overview]]
- Related: [[modules/AgentMonitoring/agent-matrix]]
