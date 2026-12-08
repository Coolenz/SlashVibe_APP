# End-to-end tests

On-demand end-to-end scenarios against the packaged Debug `dist/SlashVibe.app` and real third-party agent programs.

## Layout

- `runner.py` — harness selection, sandbox lifecycle, plan output and verdict.
- `harness/` — reusable test doubles and process drivers:
  - `mock_llm.py` — scripted turn primitives (`ToolCall`, `TextReply`).
  - `mock_anthropic.py` — Anthropic Messages SSE mock server.
  - `app.py` — packaged app prerequisites, isolated preferences domain, debug device input and unified-log capture.
  - `claude_cli.py` — `claude` CLI PTY driver.
- `scenarios/` — declarative JSON scenario cases grouped by domain (loaded by `scenarios/loader.py`; each declares its own prompt, scripted LLM turns with real tool schema, device keys, and assertions).

## Running

```bash
./Scripts/testing/run_e2e.sh [--harnesses claude-cli,...] [--list] [--keep] [--verbose]
```

Prerequisites and design details are in [Agent Monitor end-to-end testing](../../docs/modules/AgentMonitoring/end-to-end-testing.md).
