# Agent Monitor end-to-end testing

This is the target design for the end-to-end layer on Agent Monitor. None of it is in place yet. The layers and what they cover are in [Layered testing](../../architecture/testing.md).

## Why a script drives the real agent

Replay fixtures of real captures go stale with every update of the agent, and re-capturing them is manual and expensive. A scenario script drives the official agent instead, so every run produces the truth of the current version and nothing needs re-capturing. The script is the executable definition of the scenario.

## Design

```
Scenario script → mock LLM service → official agent CLI → SlashVibe (relay → ingress → island)
                ↑                                        ↓ AX click approve / answer
                └──── write-back returns, the agent continues ←────────┘
```

- **Mock LLM service**: a local HTTP service with two protocol encodings, Anthropic Messages SSE and OpenAI Responses. A scenario script is a declarative sequence of turns — tool call, tool needing approval, approval, wrap-up; the service generates the agent's responses from the script and records a request log.
- **Official agent CLI**: the real binary runs a complete turn, so the hook frames, the rollout and the session files are the real output of the current version. The version is either pinned (a stable track) or follows the latest (a drift-detection track).
- **AX automation drives only SlashVibe's own UI**, the island and the approval card. It does not click third-party GUIs.

## Three assertion surfaces

| Surface | Asserts |
|---|---|
| A, events | observation and snapshot assertions; a provider format drift turns red, and silent degradation is forbidden |
| B, workflow | the card's phase and what it displays |
| C, terminal state | the tool really ran, visible in the agent transcript, and the mock service's request log shows the returned `tool_result` — the write-back loop is proven |

## Desktop agents

The CLI and the Desktop agents share the files under `~/.claude` and `~/.codex`, and the shared read paths — rollout tail reading, hook configuration — are covered by the CLI runs above. The Desktop layer adds only incremental contracts:

- Claude.app: the shape of the GUI session store, `claude://resume` jumps, liveness probing, the GUI context of hook frames.
- ChatGPT.app: the shape of the rollouts and threads it produces.

Two probes decide whether Desktop can be orchestrated against the mock service: whether the Codex runtime of ChatGPT.app reads the custom provider in `~/.codex/config.toml`, and whether the Claude Code embedded in Claude.app honors `ANTHROPIC_BASE_URL`. If both pass, Desktop runs against the mock backend; if not, it falls back to a small smoke test against the real backend.

## What stays manual or semi-automatic

- **Codex IPC lane**: the IPC server is the ChatGPT.app main process and cannot be replaced by a mock. The real app triggers the traffic and an assertion script checks the client's behavior.
- **Approval actions inside a GUI** (the execute button of `exit_plan_mode`): they stay inside the GUI, invisible to any external client, and go to the manual checklist.
- **Visuals and motion**: onboarding playback geometry, recording overlay glyphs and layout, panel coordinates. They are checked by hand before a release.
- **Live capture from real apps**: the voice-context AX scenarios run on synthetic AX trees (`ScreenContextPipelineTests`); a live capture is not part of the repository.

End-to-end runs do not enter hostless CI. They are a local and nightly track.

## Starter slice

One protocol, one agent, one script: Anthropic SSE, the `claude` CLI, a single Bash approval script, with at least one assertion on each of the three surfaces.

## Related

- Related: [[architecture/testing]]
- Related: [[modules/AgentMonitoring/overview]]
- Related: [[modules/App/agent-island]]
