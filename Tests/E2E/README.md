# End-to-end tests

Scenarios that run the packaged Debug app and a real third-party program against a local mock of its model. Not an Xcode target: they run on demand, on a development machine.

```sh
./Scripts/testing/run_e2e.sh --list   # what would run; the run itself names anything the machine is missing
```

It needs the Debug build with the firmware rendering library, a GUI session, and no SlashVibe device attached.

- `runner.py` runs one scenario in a sandbox home; `harness/` holds the mocks and the drivers; `scenarios/` holds one scenario per JSON file.
- What is covered, and why it drives the real agent: [Agent Monitor end-to-end testing](../../docs/modules/AgentMonitoring/end-to-end-testing.md).
- Which layer a test belongs to: [Layered testing](../../docs/architecture/testing.md).

## Writing a scenario

A scenario is one JSON file under `scenarios/<domain>/<agent>/`, read by `scenarios/loader.py`.

| Field | Holds |
|---|---|
| `id` | What `--scenarios` selects and the run prints. Keep it unique. |
| `harness` | The harness that runs it: a key of `HARNESSES` in `runner.py`. |
| `summary` | One line on what the scenario checks. |
| `permission_mode` | Optional: the agent CLI's own permission mode. A scenario about approval names it, because which requests reach the app depends on the mode and the default has moved between versions. |
| `prompt`, `turns` | The session: what the user asks, then what the model does in return, one turn a request. |
| `sessions` | Several sessions in place of `prompt` and `turns`, each with a `name`. |
| `steps` | What the run does, in order. It stops at the first step that fails. |

A turn is `{"type": "tool_call", "name": …, "input": {…}}` or `{"type": "text", "text": …}`. The tool name and input are the agent's own, as the agent defines them.

A step is `{"action": …}` with:

| Action | Does |
|---|---|
| `start_session` | Starts a session; `session` names one of several. |
| `wait_blocking_relay` | Waits until the agent waits on the app: a permission request is open. `count` waits for several. |
| `open_detail` | Sends the device key that opens the focused session until the device is on its detail page. |
| `device_keys` | Sends device keys, one `ScreenInputEventKind` name each: `keys`, with `delay` first and `settle` between them. |
| `terminal_keys` | Types `text` into the agent's terminal. |
| `wait_log` | Waits for an app log line that holds `contains`; `category` narrows it to one log category. |
| `assert_tool_result` | Waits for the agent to send back a tool result that holds `contains`, a string or several. |
| `assert_transcript` | Waits for the agent's transcript to hold `contains` on a tool result line. |
| `sleep` | Waits `seconds`. |

A failing run keeps the sandbox and prints where: the app's log, each agent's screen as it stood, and `mock-<session>.requests.jsonl`, every request the agent sent its model.
