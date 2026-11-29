# Connect your own speech recognition service

SlashVibe bundles no third-party recognition service. Recognition is handed to a **speech recognition plugin**: a plugin folder containing a `manifest.json` and a small program (called an "adapter"). The adapter hands the audio SlashVibe records to any recognition service — a cloud service such as Doubao, OpenAI, Groq or Deepgram, or a model running directly on this machine. SlashVibe handles recording and writes the recognition result where you are typing.

Entry points:

1. **Plugin Management › Import plugin**: install a recognition plugin. Recognition plugins carry a "Speech recognition" tag in the list.
2. **Settings › Voice › Recognition service**: select it in the dropdown, and its config items (API Key, model, etc.) appear below. These config items are the same copy as those seen in Plugin Management, and you can change them in either place.

The dropdown also has "SlashVibe Cloud", which is built in and not a plugin, available after signing in (the same for the open-source build you build yourself); when not signed in it is marked "(sign-in required)", and pressing the dictation key prompts you to sign in or connect a recognition plugin.

> Polish and scene awareness are SlashVibe Cloud features. When a recognition plugin is selected, the App currently skips the polish step, so these two items are unavailable for now; this is not a limitation of recognition plugins themselves. Screen context can still be used: once enabled, the text on screen is handed to the adapter, which can decide whether to use it.

## Fastest start: use the ready-made examples

The repo's `Examples/speech-plugins/` has three example plugins, using only the Python 3.9 standard library and needing no `pip`.

| Example folder | Used to connect | Config to fill in |
|------------|--------|------------|
| `doubao` | Doubao (Volcengine) streaming recognition | API Key (Volcengine's X-Api-Key); choose route `standard`, or `agent-plan` for Ark Agent Plan accounts |
| `openai-compatible` | OpenAI or other services compatible with `/v1/audio/transcriptions` (Groq, whisper.cpp server, etc.) | API Key (may be left empty for a local service); model name, default `whisper-1`; API address, default `https://api.openai.com/v1` |
| `whisper-cpp` | Local whisper.cpp, fully offline | Path of the ggml model file; path of whisper-cli, defaulting to the self-built location `~/whisper.cpp/build/bin/whisper-cli` |

Steps:

1. **Plugin Management › Import plugin**, and select the example folder (for example `Examples/speech-plugins/doubao`). SlashVibe copies it into the plugin directory and leaves the original folder untouched.
2. Select it under **Settings › Voice › Recognition service**, and fill in the config per the table above.
3. Say a sentence to try it. If an error occurs, first see "What you see on errors" below; the adapter's errors are written to this plugin's "Output" and "Logs" in Plugin Management.

> **Where Python comes from**: the example manifest declares `"engine": {"type": "python", "version": "3.9"}`, and SlashVibe looks for Python on your Mac (first the login shell's `PATH`, then common install locations), so a Homebrew-installed Python also works. If there is only the system `/usr/bin/python3`, install the Xcode command line tools first (`xcode-select --install`). When no suitable Python is found, Plugin Management shows "Cannot launch" with the reason.

## Write your own

A recognition plugin = a folder:

```
my-asr/
  manifest.json
  adapter.py        ← the adapter, written in any language
```

`manifest.json`:

```json
{
  "id": "me.my-asr",
  "kind": "speech-recognition",
  "displayName": "My recognition service",
  "version": "1.0.0",
  "entry": "adapter.py",
  "engine": { "type": "python", "version": "3.9" },
  "config": [
    { "key": "apiKey",   "title": "API Key", "type": "secret" },
    { "key": "model",    "title": "Model",    "type": "choice", "options": ["fast", "accurate"] },
    { "key": "endpoint", "title": "Service address", "type": "string" }
  ]
}
```

- `kind` must be `speech-recognition`, otherwise it is treated as a device plugin. A recognition plugin cannot declare `page`.
- `engine` may be omitted, in which case the entry must be an executable file (with a shebang and `chmod +x`).
- The three reserved config key names have fixed purposes and types: `apiKey` (must be `secret`) is handed to the adapter via the environment variable `SLASHVIBE_API_KEY`; `model` (`string` or `choice`, and `choice` is a dropdown in the UI) goes into `start.model`; `endpoint` (`string`) goes into `start.endpoint`. Those not needed may be left undeclared.
- No need to declare screen context, OCR or hot-word switches: SlashVibe gives every recognition plugin these three switches, shown on the "Settings" tab in Plugin Management and in Settings › Voice. Screen context and OCR take effect only when the master switches in Settings › Voice are also on (when a master switch is off, the switch in the plugin is greyed out with the reason stated); hot words depend only on the plugin switch. When off, SlashVibe neither collects nor sends, and the adapter need not care.
- Other config items can be named freely, and the adapter reads them from the JSON file pointed to by the environment variable `SLASHVIBE_PLUGIN_CONFIG`.

For the adapter's full protocol see [Speech recognition adapter protocol v1](speech-adapter-protocol-v1.md); the key points are:

- **One process per dictation**: started when the dictation key is pressed and exits after the dictation ends.
- **Format**: read JSON line by line from standard input; you receive `start` first, then `audio` (base64-encoded 16-bit mono PCM, about 100 ms each), and finally `finish`. Along the way you may also receive `context` (text on screen) and `pause` (a hint of a pause in speech).
- **Replies**: write JSON line by line to standard output. Write `ready` first (within 10 seconds), write `final` when text is recognized, and finally write `done` and exit; write `error` on errors.
- **Runtime environment**: `PATH` is your login shell's `PATH`, the working directory is not fixed, and files should use absolute paths.

A minimal adapter (replies only with fixed text, to confirm the pipe works):

```python
import json, sys
print(json.dumps({"type": "ready"}), flush=True)
for line in sys.stdin:
    if json.loads(line)["type"] == "finish":
        print(json.dumps({"type": "final", "text": "The adapter works"}), flush=True)
        print(json.dumps({"type": "done"}), flush=True)
        break
```

After writing it, select this folder with "Import plugin" to install; after changing code, import again, and the same id is replaced directly with config kept.

## What you see on errors

| Message | Common cause | What to do |
|------|----------|--------|
| The selected recognition plugin is disabled | The selected plugin was turned off or uninstalled in Plugin Management. SlashVibe does not switch to another recognition service automatically | Re-enable it in Plugin Management, or pick another recognition service in Settings |
| The recognition service is not configured yet | The adapter reported `not-configured`, for example the Key is not filled in or the route is wrong | Go back to Settings and complete it; check the `message` in the plugin log |
| Cannot read the recognition plugin's config | The plugin's config file is corrupted or its permissions were changed | Fill in the config again in Settings or Plugin Management (the config file is rewritten) |
| The recognition plugin cannot run | No suitable Python / Node is found, or the entry file does not exist or lacks execute permission | See the reason in Plugin Management |
| The recognition service rejected the API Key | The Key is wrong, expired or lacks permission | Check in the provider's console |
| Cannot reach the recognition service you set | The adapter did not reply `ready` within 10 seconds, or it reported it cannot reach the service | Check the service address; for a local service confirm it is running first |
| Network unavailable | This machine is offline | After reconnecting, you can retry in Records |
| Recognition service quota exhausted or rate limited | The account balance is insufficient, or requests are too frequent | Check in the provider's console |
| The recognition plugin failed to recognize | The adapter crashed, exited without replying `done`, output was not JSON, or timed out | See this plugin's log in Plugin Management (the tail of what the adapter wrote to standard error is recorded there) |

As long as sound was recorded, the recording is saved when recognition fails. After fixing the config, you can retry in Records.
