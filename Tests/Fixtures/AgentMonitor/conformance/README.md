# Conformance fixtures

Synthetic fixtures replayed by the T# scenarios in
`Tests/SlashVibeLogicTests/App/AgentMonitor/Conformance/`. Each fixture was distilled
from a real capture under `Tests/Fixtures/AgentMonitor/replay/`; the provenance is
registered per scenario below.

## codex/t1-parallel-permissions

- Scenario: T1 ([reduction.md "Requests"](../../../../docs/modules/AgentMonitoring/design/reduction.md#requests))
  — parallel PermissionRequests in the same turn arrive out of order.
- Source: `replay/codex/hook/session-019fb7ba-cb18-7a21-9581-be2727c87793.payloads.jsonl`
  (real capture). Two PreToolUse + PermissionRequest pairs were taken
  (curl baidu.com / curl httpbin.org) and their `turn_id`s aligned to form one
  parallel turn. A real same-turn parallel capture still needs to be collected and
  swapped in (the binding rule in reduction.md "Requests").
- Frame order (payloads / contexts aligned by line):
  0=Pre(baidu) 1=Pre(httpbin) 2=Permission(baidu) 3=Permission(httpbin)
- contexts are normalized to the `HookInvocationContext` contract (ISO 8601
  `captured_at` + numeric `parent_pid`). The raw context lines under `replay/` use
  the capture pipeline's compact form (`20260731T103143Z` + string pid) and must
  **not** be fed to the production decoder directly — synthesizing a conformance
  fixture from replay requires this conversion.

## claude/t1-parallel-permissions

- Scenario: T1 ([reduction.md "Requests"](../../../../docs/modules/AgentMonitoring/design/reduction.md#requests))
  — parallel PermissionRequests in the same turn arrive out of order.
- Source: `replay/claude/hook/session-6e3c1524-781f-48f1-8196-7b40b6e4c289.payloads.jsonl`
  (real capture). Two PreToolUse + PermissionRequest pairs were taken
  (Write hi.txt / Write no.txt — same tool name, different `file_path` digests, so
  FIFO and content matching stay distinguishable), with `prompt_id` aligned to one
  turn. A real same-turn parallel capture still needs to be collected and swapped in
  (the binding rule in reduction.md "Requests").
- Frame order (payloads / contexts aligned by line):
  0=Pre(hi.txt) 1=Pre(no.txt) 2=Permission(hi.txt) 3=Permission(no.txt)
- contexts are normalized to the contract format as well.

## <agent>/t2-denied-permission

- Scenario: T2 ([reduction.md "Requests"](../../../../docs/modules/AgentMonitoring/design/reduction.md#requests))
  — a denied permission leaves no terminal event.
- Source (four frames from the real denial path, 0=UPS(turnA) 1=PreToolUse
  2=PermissionRequest 3=UPS(turnB)):
  - claude: `replay/claude/hook/session-6e3c1524-781f-48f1-8196-7b40b6e4c289.payloads.jsonl` lines 20/21/22/24
    (after the Write no.txt approval is denied there is no Post\* at all; the user
    sends the next prompt directly).
  - codex: `replay/codex/hook/session-019fb7ba-cb18-7a21-9581-be2727c87793.payloads.jsonl` lines 15/16/17/18
    (after the httpbin curl approval there is no Post\*, only the next
    UserPromptSubmit; turn 21b1 → 4ea2).
- contexts take the original line at the same index per frame (`occurredAt` must
  increase with frame order) and are normalized to the contract format.

## codex/t3-ambient-frame

- Scenario: T3 ([codex.md "Live events"](../../../../docs/modules/AgentMonitoring/design/agents/codex.md#live-events))
  — an ambient frame without `transcript_path` is ignored whole and creates no card.
  Only Codex is registered for it.
- Frame 0 = `replay/codex/hook/session-019fb7ba-cb18-7a21-9581-be2727c87793.payloads.jsonl` line 18 (real UPS
  with `transcript_path`, creates the session); frame 1 = the approval frame on
  line 17 with `del(.transcript_path)` (synthetic ambient shape). contexts are
  normalized as above.

## <agent>/t4-subagent-late-stop

- Scenario: T4 ([reduction.md "Activity"](../../../../docs/modules/AgentMonitoring/design/reduction.md#activity))
  — a subagent's late stop arriving across turns is attributed by `agent_id`.
- claude (5 frames, all real): `replay/claude/hook/session-6e3c1524-781f-48f1-8196-7b40b6e4c289.payloads.jsonl`
  lines 44/45/46/49/60 — SubagentStart `aa14b569` belongs to the cd3b3114 turn, but
  its stop arrives two turns later (in the 53fccf0e turn context), which is the
  cross-turn shape by construction.
- codex (6 frames): `replay/codex/hook/session-019fb7ba-cb18-7a21-9581-be2727c87793.payloads.jsonl`
  lines 18/19/20/21/22/26. **Single-field synthesis**: the raw UPS frame on line 22
  carried `agent_id` (its message was routed into the subagent context and did not
  open a new main turn); `del(.agent_id)` turns it into the shape "user sends a new
  main turn while a subagent is running".
- Frame order: codex 0=UPS(turnA) 1=Pre(spawn_agent) 2=Post(spawn_agent)
  3=SubagentStart 4=UPS(turnB) 5=SubagentStop; claude 0=UPS(turnA) 1=Pre(Agent)
  2=SubagentStart 3=UPS(turnB) 4=SubagentStop. contexts are normalized as above.

## <agent>/t5-invalid-frames

- Scenario: T5 ([reduction.md "Activity"](../../../../docs/modules/AgentMonitoring/design/reduction.md#activity))
  — an invalid-frame matrix: every frame must be rejected with a readable diagnosis,
  never degraded silently.
- codex, 4 frames: empty object / SessionStart renamed to an unknown event / the
  PreToolUse on line 16 with `del(.tool_use_id)` / a non-JSON line.
- claude, 5 frames: empty object / SessionStart renamed to an unknown event / the
  UserPromptSubmit on line 2 with `del(.prompt_id)` / the AskUserQuestion approval on
  line 32 with `del(.tool_input.questions)` / a non-JSON line.
- contexts duplicate the normalized single line solely to satisfy the harness
  loading contract (bad frames are rejected before decoding).

## claude/t13-dual-source-question

- Scenario: T13 ([reduction.md "Dual-source lifecycle"](../../../../docs/modules/AgentMonitoring/design/reduction.md#dual-source-lifecycle-hook--persisted))
  — one AskUserQuestion lifecycle replayed independently from either the hook or the
  transcript source, and both sources arriving repeatedly in either order, must reduce
  to exactly one ended tool and one answered question.
- hook source: `replay/claude/hook/session-6e3c1524-781f-48f1-8196-7b40b6e4c289.payloads.jsonl` lines 30–34.
- transcript source: `replay/claude/transcript/6e3c1524-781f-48f1-8196-7b40b6e4c289.jsonl` lines 96, 99, 101.
- The fixture is split into `.hook.payloads/.hook.contexts` and `.transcript`, keeping
  the same `prompt_id` / `tool_use_id` so cross-source idempotent identity is testable.
