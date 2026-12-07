---
kind: reference
---

# Agent matrix: what each agent fills in

One row for every item the [process](design/process.md) hands to the agent, one column for each agent. Each cell is the short answer and links to the section of the agent's chapter that has the detail. A new agent is a new column.

"None" means the agent supplies nothing for that item; "—" means the item does not arise for it.

## Hook installation

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| Where the configuration lives; marker namespace | `~/.claude/settings.json`; `# slashvibe-` | `~/.codex/hooks.json`, trust in `config.toml`; `# slashvibe-` | `~/.config/opencode/plugins/slashvibe/{server.js,tui.js}`; a marker inside the files | None: no hooks |
| Events, and which need an answer | 13 managed; `PermissionRequest` | 8 managed; `PermissionRequest` | The service's events through the plugin; an approval | None |
| How a handler is trusted | None | `CodexHookTrustWriter` writes `trusted_hash` entries | None | None |
| Relay socket | `state/claude-code.sock` | `state/codex-cli.sock` | `state/opencode.sock` | None |

Detail: [Claude](design/agents/claude.md#hook-installation), [Codex](design/agents/codex.md#hook-installation), [OpenCode](design/agents/opencode.md#hook-installation), [Grok Bot](design/agents/grok-bot.md#hook-installation).

## Perception

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| GUI channel | GUI Code list `local_*.json`: desktop running, list member, not archived | threads table of `state_<N>.sqlite`: every unarchived session | None | roster `*.blob`: desktop running |
| CLI channel | Registry `~/.claude/sessions/<pid>.json` × `pgrep -x claude`, with the headless filter | `lsof -c codex` with the TTY filter | TUI viewer records `<state>/opencode-viewers/<pid>.json` (the only channel) | None |
| Reliability, merge order | GUI authoritative, registry best effort; registry first | GUI authoritative, CLI best effort; GUI first | TUI best effort; service absent authoritative; one channel | Host authoritative; one channel |
| Host process identity | `AgentAppRunningDetector` | `AgentAppRunningDetector` | None: the service process is the executor | `AgentAppRunningDetector` |
| Reachability probe, and the facts of a round | `ClaudeReachabilityDetector`: live `claude` processes, the desktop app | `CodexReachabilityDetector`: CLI windows, the desktop app | `OpenCodeReachabilityDetector`: the service, the TUI records | `AgentAppRunningDetector` alone: the desktop app |

Detail: [Claude](design/agents/claude.md#perception), [Codex](design/agents/codex.md#perception), [OpenCode](design/agents/opencode.md#perception), [Grok Bot](design/agents/grok-bot.md#perception).

## Discovery

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| The index and its cap | Registry and GUI store; 24 per GUI store root, the registry bounded by its live processes | threads table; 24, taken in SQL | `session_v2` in `opencode.db`; 200 | `roster.last-roster`; the whole roster |
| Discovery condition | The registry holds it, or the desktop runs and it is a GUI list member | Unarchived, inside the window | A live TUI exists; unarchived sessions in the window | Desktop running; the row is not hidden |
| Title and working directory | `ai-title` or `custom-title`, searched backwards; transcript header | `name`, else `title`; `cwd` | Columns of `session_v2` | Bot name; none |
| A missing activity time | Admit | Skip | Skip | Skip |
| Session surface | With the claim, by the discovery condition | Window held → `.cli`; GUI running → `.gui` | With the claim | `.gui` |
| Jump target | Resolver first, GUI deep link as fallback, else `heldWithoutAnchor` | `lsof` → terminal anchor; else the GUI deep link | TUI terminal, re-issued every 3 seconds | Application anchor, one per bot |

Detail: [Claude](design/agents/claude.md#discovery), [Codex](design/agents/codex.md#discovery), [OpenCode](design/agents/opencode.md#discovery), [Grok Bot](design/agents/grok-bot.md#discovery).

## Record reading

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| Where the record is | `~/.claude/projects/**/*.jsonl` | `~/.codex/sessions/**/rollout-*.jsonl` | None: nothing is replayed | `transcript.replicas.<botId>` |
| Turn start, end, failure, interruption | `user` with `promptId`; `end_turn`; no turn-level failure line (a tool's `is_error`); `[Request interrupted by user` | `task_started` or `turn_started`; `task_complete`; `task_complete` with an `error` object; `turn_aborted` | None | `message` with role `user`; once the bot has answered; —; — |
| Lines carrying content | `tool_use`, `tool_result`, `toolUseResult.answers` | `item_completed` items; `function_call` for `request_user_input` and `update_plan`; `<proposed_plan>` | None | `send-message` text |
| Which time is activity | The transcript's last real turn line | Listing `recency`, the real turn start | `max(time_busy, time_idle)` | `lastActivityAt`, else `updatedAt` |

Detail: [Claude](design/agents/claude.md#record-reading), [Codex](design/agents/codex.md#record-reading), [OpenCode](design/agents/opencode.md#record-reading), [Grok Bot](design/agents/grok-bot.md#record-reading).

## Live events

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| Event names and payload fields | The 13 managed events; `permission_mode` gives the approval level | The 8 managed events; `turn_id`, `transcript_path` | Plugin frames; catalog in `OpenCodeHookPayload` | None |
| Frames without session identity | No `session_id`: rejected | No `transcript_path`: dropped | No `sessionID`: rejected; a tool frame without a tool name: rejected as a whole | None |
| Turn id; tool id | `prompt_id`; `tool_use_id` | `turn_id`; `tool_use_id` on `PreToolUse` only | `sessionID` in the event; turn key and tool name filled in by the plugin | None |
| Pairings the lane needs | Tool permission; form batch | Tool permission | None | None |
| Yield rule per surface | None | `{gui: always, unknown: always, cli: autoDecidedOnly}` | None | None |

Detail: [Claude](design/agents/claude.md#live-events), [Codex](design/agents/codex.md#live-events), [OpenCode](design/agents/opencode.md#live-events), [Grok Bot](design/agents/grok-bot.md#live-events).

## Reduction

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| Native ids | `session_id`; `prompt_id`; `tool_use_id`; a question's native id, else its text | `session_id`; `turn_id`; `tool_use_id` or item `id`; `codex-ipc:<type>:<id>`; message item id plus question index | Session id; a child session under its parent | `SessionID(.grokBot, botId)`; `requestId`, else `seq:<n>` |

Detail: [Claude](design/agents/claude.md#reduction), [Codex](design/agents/codex.md#reduction), [OpenCode](design/agents/opencode.md#reduction), [Grok Bot](design/agents/grok-bot.md#reduction).

## Judgment

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| What the record writes on interruption | `[Request interrupted by user…]` | `turn_aborted` | None: the live event `session.execution.interrupted` | None |

Detail: [Claude](design/agents/claude.md#judgment), [Codex](design/agents/codex.md#judgment), [OpenCode](design/agents/opencode.md#judgment), [Grok Bot](design/agents/grok-bot.md#judgment).

## Presentation

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| Prompt display | Pass through | Wrapper stripped after `## My request:` | — | — |
| What cannot reach a surface | — | — | Not on the device screen | — |

Detail: [Claude](design/agents/claude.md#presentation), [Codex](design/agents/codex.md#presentation), [OpenCode](design/agents/opencode.md#presentation), [Grok Bot](design/agents/grok-bot.md#presentation).

## User actions

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| Requests and their capability | Approval, question and plan: `writeBack`; MCP form or link: `sourceOnly` | Approval `writeBack`; sync question `writeBack` on desktop, read-only on CLI; async question `writeBack`; plan `sourceOnly`; MCP form and identity check `dismissOnly` | Approval `writeBack`; question and form read-only | None produced |
| Jump targets: pushed, inferred | Pushed by the hook frame; inferred from registry → pty → host terminal, else the GUI deep link | Inferred only: `lsof` → terminal anchor, else the GUI deep link | Inferred only: the TUI host | One application anchor per bot |

Which request each surface offers is in the [support status](support-status.md#capability-by-agent). Detail: [Claude](design/agents/claude.md#user-actions), [Codex](design/agents/codex.md#user-actions), [OpenCode](design/agents/opencode.md#user-actions), [Grok Bot](design/agents/grok-bot.md#user-actions).

## Write-back

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| Channel and method per request | The hook reply on the blocking connection (`RelayResponseSerializer`) | Hook reply (CLI approvals); desktop IPC follower methods; a steer for the async question | `ctx.permission.reply`, inside the service | None |

Detail: [Claude](design/agents/claude.md#write-back), [Codex](design/agents/codex.md#write-back), [OpenCode](design/agents/opencode.md#write-back), [Grok Bot](design/agents/grok-bot.md#write-back).

## Side channels

| Handed to the agent | Claude | Codex | OpenCode | Grok Bot |
|---|---|---|---|---|
| Quota source | statusLine push and the Desktop cache; every 15 seconds | app-server `account/rateLimits/read`; every 60 seconds | None | None |
| On-disk viewed state | `lastFocusedAt` in `local_*.json` | The unread set in `.codex-global-state.json` | None | None |
| Token usage fields | Transcript lines | Rollout lines | None | None |

Detail: [Claude](design/agents/claude.md#side-channels), [Codex](design/agents/codex.md#side-channels), [OpenCode](design/agents/opencode.md#side-channels), [Grok Bot](design/agents/grok-bot.md#side-channels).

## Start, pause and exit

Nothing for any agent: each one registers a single plane with the runtime (see [the data plane](design/data-plane.md)).

## Related

- Authority: [design.md](design.md), [the process](design/process.md)
- Tests: `Tests/SlashVibeLogicTests/App/AgentMonitor/` (the `Conformance/` folder holds the shared hook scenarios; samples in `Tests/Fixtures/AgentMonitor/conformance/`)
- Implemented by: `Sources/SlashVibeApp/Composition/AgentRegistration.swift`
