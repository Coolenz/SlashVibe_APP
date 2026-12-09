# Agent Monitor end-to-end testing

One harness is in place: scenarios for the `claude` CLI run the real app and the real CLI against a mock model, with the user's part played on the simulated device or in the agent's terminal ([What is in place](#what-is-in-place)). The other harnesses, the second protocol encoding and the pinned-version track are target design, and each says so where it appears. The layers are in [Layered testing](../../architecture/testing.md); how the suite is laid out and how a scenario is written is in its README under `Tests/E2E/`.

## Why a script drives the real agent

Replay fixtures of real captures go stale with every update of the agent, and re-capturing them is manual and expensive. A scenario drives the official agent instead, so every run produces the truth of the current version and nothing needs re-capturing. The scenario file is the executable definition of the scenario.

## Design

```
Scenario file → mock LLM service → official agent CLI → SlashVibe (relay → ingress → coordinator)
                ↑                                      ↓ the device screen, drawn by the simulated device
                └──── the answer returns, the agent continues ←──── a key press on the device ────┘
```

- **Mock LLM service**: a local HTTP service that answers the agent in its provider's format — for the `claude` CLI, the Anthropic Messages format (`POST /v1/messages`, server-sent events) — from scripted turns, and records every request. A turn is a tool call or a text reply. A tool call carries the agent's real tool name and input, as the agent documents them: the tools differ between agents, so a scenario is written in its agent's own schema rather than through one shared schema. Target: an OpenAI Responses encoding as well, for the harnesses that speak it.
- **The official agent program, by harness**: a harness is one agent program on the machine — the `claude` CLI and the Claude desktop app are two harnesses, because the app embeds its own Claude Code and reads and writes differently ([Desktop agents](#desktop-agents)). The real program runs a complete turn, so the hook frames, the rollout and the session files are the real output of the current version. `AskUserQuestion` exists only in the interactive mode — `-p` offers no such tool — so the CLI runs in a pseudo-terminal, with its first-run dialogs (onboarding, theme, the API key in the environment, trust in the folder) answered in advance inside the sandbox. Those keys are the CLI's own and may move between versions: a run that never reaches the model reports the agent's screen. Target: a pinned version (a stable track) or the latest (a drift-detection track).
- **The device screen is the user's surface**, and the simulated device stands in for it. It runs the screen firmware and receives the same snapshot transactions as a real device, so a scenario answers from the device with key presses. The presses go in through the app's debug input channel: in a Debug build started with `SLASHVIBE_DEBUG_DEVICE_INPUT=stdin`, standard input carries the device's debug keys, one `ScreenInputEventKind` name a line, and each is sent to the current device endpoint as the debug keys are. Nothing takes the keyboard focus: under that launch the app activates itself for nobody and opens no home window, as it otherwise does on a cold launch. The device window may be covered by other windows or sit on another desktop: under that launch the simulated device's screen keeps running while it is covered, as it otherwise runs only while it is on screen. The Agent Island is a debug surface; driving it by AX automation is optional.
- **One sandbox home** serves the app and the agent: both are started with the sandbox as the home directory (`HOME`, `CFFIXED_USER_HOME`), and every file follows it — the agent's settings and sessions, the app's support directory, the hook socket. The app's preferences cannot follow a home directory: macOS answers `UserDefaults` from the user's real preferences whatever the home says. They get a domain of the run's own instead (`SLASHVIBE_DEBUG_PREFERENCES_DOMAIN`, `com.slashvibe.desktop.e2e`), seeded before the run — onboarding complete, the Claude integration consented, the simulated device window on, no account — and deleted after it. Monitoring then starts with no one at the keyboard, and a run leaves the user's agent configuration, sessions and app settings untouched.

## Three assertion surfaces

| Surface | Asserts | Read from |
|---|---|---|
| A, events | observation and snapshot assertions; a provider format drift turns red, and silent degradation is forbidden | the mock service's request record |
| B, device screen | the focused task, the page, and the intent a key press produces | the app's unified log: `Screen navigation page=… task=…`, `submitted Screen question response` |
| C, terminal state | the agent's transcript shows the answer as the tool result, and the mock service's request log carries it in the next turn — the write-back loop is proven | the transcript under the sandbox, the mock service's request record |

## What is in place

Only the `claude-cli` harness has scenarios. Each is one JSON file under `Tests/E2E/scenarios/agent_monitor/claude/` with its `id` inside, and `./Scripts/testing/run_e2e.sh --list` prints the ids on the checkout. The other harnesses are listed all the same, so the plan says what is on the machine and why a harness does not run.

| Harness | Agent | State |
|---|---|---|
| `claude-cli` | Claude | the scenarios below |
| `claude-desktop` | Claude | no scenario; the probe in [Desktop agents](#desktop-agents) decides whether the mock can stand in for its model |
| `codex-cli` | Codex | no scenario yet |
| `codex-desktop` | Codex | stays manual ([What stays manual or semi-automatic](#what-stays-manual-or-semi-automatic)) |
| `opencode` | OpenCode | no scenario yet |

They cover what a user meets in a Claude Code CLI session: choice questions in their shapes — single, multi-select, several in one request, long text, a second round, a second session — a request cancelled in the terminal, a tool permission request, and leaving plan mode.

## Desktop agents

The CLI and the Desktop agents share the files under `~/.claude` and `~/.codex`, and the shared read paths — rollout tail reading, hook configuration — are covered by the CLI runs above. The Desktop layer adds only incremental contracts:

- Claude.app (`claude-desktop`): the shape of the GUI session store, `claude://resume` jumps, liveness probing, the GUI context of hook frames.
- ChatGPT.app: the shape of the rollouts and threads it produces.

Two probes decide whether Desktop can be orchestrated against the mock service: whether the Codex runtime of ChatGPT.app reads the custom provider in `~/.codex/config.toml`, and whether the Claude Code embedded in Claude.app honors `ANTHROPIC_BASE_URL`. If both pass, Desktop runs against the mock backend; if not, it falls back to a small smoke test against the real backend.

## What stays manual or semi-automatic

- **Codex IPC lane**: the IPC server is the ChatGPT.app main process and cannot be replaced by a mock. The real app triggers the traffic and an assertion script checks the client's behavior.
- **Approval actions inside a GUI** (the execute button of `exit_plan_mode`): they stay inside the GUI, invisible to any external client, and go to the manual checklist.
- **The hardware track**: what only a real device proves — USB transport (fragmentation, acknowledgement, retransmission, reconnect), firmware update, the TX controller, LED and power, the UAC2 microphone and speaker, and firmware versions other than the one the simulated device is pinned to. It is checked before a release and on a machine with a device attached.
- **Visuals and motion**: onboarding playback geometry, recording overlay glyphs and layout, panel coordinates. They are checked by hand before a release.
- **Live capture from real apps**: the voice-context AX scenarios run on synthetic AX trees (`ScreenContextPipelineTests`); a live capture is not part of the repository.

End-to-end runs do not enter hostless CI. They run on a development machine on demand.

## Running

The run is on demand and by harness. `--harnesses claude-cli,claude-desktop` names the harnesses to test; without it every harness that has a scenario runs, and `--scenarios` narrows those to scenario ids. Before anything runs, the plan is printed: which harnesses will run and what each puts together, and which will not, with the reason — no scenario yet, its program is not installed, or it was not selected. A harness nobody asked for is skipped when it cannot run; one that was asked for is reported at the end, the verdict is `RESULT: INCOMPLETE`, and the run exits with status 2. `--list` prints the plan and exits.

What the run needs on the machine is in the suite's [README](../../../Tests/E2E/README.md). Beyond that a harness needs its agent program, which the plan prints with its version or reports as not installed.

## Related

- Related: [[architecture/testing]]
- Related: [[modules/AgentMonitoring/overview]]
