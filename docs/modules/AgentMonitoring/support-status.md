---
kind: reference
---

# AgentMonitoring support status

What each agent and each display surface supports today. This page records the current implementation only. A row whose current behavior differs from the target says so in its Gap column and where the target is tracked. The rules behind each row are in the [design.md](design.md) chapter family.

## Capability by agent

A user meets several kinds of things to handle in an agent session. Each cell answers one question: when this happens, can SlashVibe handle it for the user?

| | Tool approval | Sync question | Async question | Plan confirmation | MCP form / identity check | MCP sign-in |
|---|---|---|---|---|---|---|
| Claude Code (CLI and desktop share one core) | Actionable | Actionable | — | Actionable | Read-only | Read-only |
| Codex CLI | Actionable | Read-only | Read-only | Read-only | Not integrated | Not integrated |
| Codex desktop | Actionable | Actionable | Actionable | Read-only | Decline only | Not integrated |
| OpenCode (TUI, `opencode run` and desktop App, one background service) | Actionable | Read-only | — | — | Not integrated | Unverified |
| Grok Bot (desktop App, read-only cache) | — | Read-only | — | — | — | — |

Status meanings (the code's capability names are in brackets):

- **Actionable** (`writeBack`): the user submits on the card and the result is written back to the agent.
- **Decline only** (`dismissOnly`): the card can send decline or cancel only; the main action is completed in the agent's app.
- **Read-only** (`sourceOnly`): the card shows the request and offers a jump back; the user handles it in the agent's own interface.
- **Not integrated**: the agent has the mechanism and SlashVibe has no handling path yet.
- **Unverified**: SlashVibe has no handling path, and whether the agent has the mechanism was not verified.
- **—**: the agent has no such mechanism, on an earlier conclusion. What was verified is that SlashVibe has no handling path; the agent's side was not re-checked.

Tool approval includes MCP tool calls: Claude Code and OpenCode take them through the ordinary approval path, and Codex desktop builds the card through a separate channel with the same result.

## Cell notes

| Agent · request | Current behavior | Reason | Gap |
|---|---|---|---|
| Claude Code · tool approval, sync question | Submitted on the card; the decision goes back through the hook. | Both hook events are blocking, so the agent waits for the reply. | — |
| Claude Code · plan confirmation | Four options: auto mode, manual approval, ask for changes, reject. | — | — |
| Claude Code · MCP form, sign-in | The card reminds and jumps back to Claude; the user completes the action there, and the result event closes the card. | The elicitation hook is installed as non-blocking. | — |
| Codex CLI · tool approval | In manual approval mode the decision goes back through the hook. In auto mode no card is built and no decision is written; Codex runs its own approval flow. | An auto-mode session has nobody to answer, and a blocking hook would hang the agent. | — |
| Codex CLI · sync question, async question | Read-only; the user answers in the terminal. | A CLI session has no desktop channel. | — |
| Codex · plan confirmation | Read-only, with no options. | Codex desktop accepts no externally initiated plan confirmation. | Blocked on the Codex side; revisit when it opens an external method ([codex-contracts](design/agents/codex-contracts.md)). |
| Codex CLI · MCP form, identity check, sign-in | No handling path. | The eight managed hook events include no elicitation event. | — |
| Codex desktop · tool approval | The card is built from the desktop's native request and written back over the desktop channel; the hook always yields for desktop sessions. An MCP tool approval arrives through the elicitation channel with the same result. | A successful write-back means delivery only; the card closes when the request leaves the desktop's pending list. | — |
| Codex desktop · sync question | The rollout question is matched to a pending desktop request, then written back. | — | — |
| Codex desktop · async question | The submission carries the answered questions only; the card closes when every question has an answer. | Async questions do not block the turn, so they can be answered in parts. | — |
| Codex desktop · MCP form, identity check | The card can send decline or cancel only. The form is filled in Codex's main window; the identity check runs in Codex's own flow. | — | — |
| Codex desktop · MCP sign-in | No card; the parser records an ignore reason. | — | Not integrated in the first version. |
| OpenCode · tool approval | The plugin delivers the approval as a blocking frame and writes the card's decision back; whichever side answers first wins. | — | — |
| OpenCode · sync question | Read-only; the user answers in OpenCode. | — | Version 1 questions are read-only. |
| OpenCode · MCP form | A form without a session owner is dropped. | — | — |
| Grok Bot · all requests | Read-only cache: one session per bot, with the latest turn and a jump anchor. A request that waits for the user (a secret, an e-mail confirmation, a form, a widget) is shown as end-of-turn text. | Domain has no type for "needs a person but has no specific question". | No card for such requests. A bot that replies once and keeps working is judged completed; this limitation of the cache is recorded in the code. |

A Gap of — means the row is the current state: neither the code nor the documents record a target.

## Display surfaces

| Surface | Role | Agents shown | What the card offers | Limits | Gap |
|---|---|---|---|---|---|
| Device screen | User-facing | Claude Code, Codex, Grok Bot | A choice-type sync question is answered on the device when the whole group can be answered there. A tool approval, a plan confirmation and any other question offer one action, "Open on Mac", which jumps to the agent's session on the Mac. With nothing pending, the action opens the session. Quota is a widget at board level. | 20 cards; sessions without a main turn are left out | Version 1 of the device dashboard does not show OpenCode sessions. Target: show them. No tracking issue was found. |
| Simulated device window | Developer switch `deviceWindow.enabled`, off by default. Stands in for the device when none is connected; mirrors the device read-only when one is. | Same as the device screen | Same as the device screen | Same as the device screen | — |
| Agent Island | Developer switch `agentIsland.enabled`, off by default. Compiled into every build. | All four agents | Submits every request that has a write-back channel (approve, decline, answer, the four plan options). A decline-only request gets one cancel button. Jump back; unread dot. Shows more than the device screen: tools, subagents, task list, approval level, quota. | No cap on the list. Quota shows for Claude Code and Codex only. | Unread has two recorded gaps: a local CLI session has no viewed signal and clears only on jump, and reading inside the GUI produces no signal. |

## Related

- Authority: [design.md](design.md)
- Related: [overview.md](overview.md)
- Implemented by: the response capabilities in `UserInputResponseCapability`; the device projection in `Sources/SlashVibeApplication/Display/AgentMonitorDisplayProjection.swift`
