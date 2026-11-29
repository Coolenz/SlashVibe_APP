---
doc_type: spec
status: active
project: slashvibe
module: VoiceInput
tags:
  - speech
  - open-source
---

# Speech recognition adapter protocol v1

SlashVibe does not connect directly to any recognition provider. The App is responsible for: capturing audio (the Mac microphone or the device microphone), streaming the audio out while recording, writing the recognition result to the current input location or the clipboard, and saving records and retrying. **Recognition itself is handed to an "adapter" that you write**. An adapter can run a model locally, or connect to any cloud service (Doubao, Deepgram, OpenAI and so on); which one to use and how to connect are entirely up to you.

Voice input is by nature "audio streams out continuously, text streams back". This protocol defines only that one message flow, and the differences among providers' wire protocols are handled by the adapter itself. The SlashVibe Cloud built into the official App does not go through this protocol.

## 1. Transport

v1 has only one transport: **a local program + standard input/output**.

- An adapter is installed as a **speech recognition plugin**: the `manifest.json` in the plugin folder states `"kind": "speech-recognition"`, and `entry` points to the adapter (for the format see [plugin-package-v1](../EmbeddedSystemIntegration/plugin-package-v1.md)). The user imports it in "Plugin management" and selects it in "Settings › Voice › Recognition service". It can be written in any language: when `engine` is declared the entry is run by the interpreter the App resolves, otherwise the entry itself must be executable (`chmod +x`).
- **One process per dictation**: it is started when the dictation key is pressed and exits after the session ends. A self-contained entry is started with no command-line arguments; in engine mode the only argument is the absolute path of the entry.
- **Message format**: both standard input and standard output are **UTF-8 encoded JSON Lines**, one message per line, and each message carries a `type` field.
- **Standard error**: write whatever you like; the last 600 bytes are written into the SlashVibe log for troubleshooting.
- **Future extension**: v1.1 plans to add a "connect to a WebSocket address" transport, with exactly the same messages, only carried in text frames.

## 2. Messages

### App → adapter (standard input)

| `type` | Fields | Meaning |
|--------|------|------|
| `start` | `version` (fixed at 1), `sampleRate`, `encoding` (fixed at `pcm_s16le`), `channels` (fixed at 1), `language` (two-letter primary language, such as `zh`; `null` means auto-detect), `hotwords` (array of strings), `model` (the value of the plugin config item `model`; empty string when not declared or not filled in), `endpoint` (the value of the plugin config item `endpoint`; `null` when not declared or not filled in; an optional field added in v1), `contextPlanned` (boolean: whether a `context` will be sent after this session) | The first message, sent only once per session |
| `audio` | `data`: base64-encoded PCM | Sent while recording, each carrying about 100 ms of audio |
| `context` | `lines`: text lines of the screen context (array of strings) | Sent at most once; it may arrive at any moment while audio is being sent, or may not come at all (capture failed or not authorized). It is sent only when the user has turned on the "Screen context" switch; it is never sent when `contextPlanned` is `false`. Suitable for handing to services that support context, to improve proper-noun recognition |
| `pause` | None | The App detected a clear pause (rules in [custom-speech](custom-speech.md) "Pause hints"). This is only a hint: a whole-utterance model can cut a segment here, and a streaming service can ignore it |
| `finish` | None | The key was released and no more audio will follow |
| `cancel` | None | The user cancelled. The adapter should exit as soon as possible and does not need to reply |

After `start` is sent, the App starts sending `audio` immediately without waiting for the adapter to reply `ready`. The adapter can buffer the audio first and send it out once the connection is established.

### Adapter → App (standard output)

| `type` | Fields | Meaning |
|--------|------|------|
| `ready` | None | The adapter is ready, for example already connected to the provider. It must be sent within **10 seconds**, otherwise it is treated as "unreachable" |
| `partial` | `text` | An optional interim transcript. The v1 App only writes a log line and does not display it |
| `final` | `text` | A piece of finalized text; it can be sent 0 to many times, and the App joins them in order: when both sides are ASCII characters a space is added between them, and Chinese and Japanese are joined directly. Do not resend text that was already sent earlier |
| `done` | None | After `finish` is received, all `final` messages have been sent. Exit the process after sending `done` |
| `error` | `code`, `message` | A fatal error occurred; exit after sending it. For the values of `code` see section 4 |

## 3. Timing and timeouts

```
App                          Adapter
 │── start process ───────────▶│
 │── start ───────────────────▶│── connect to provider / load model
 │── audio, audio, … ─────────▶│
 │◀─────────────────── ready ──│   (within 10 s)
 │── audio … pause … audio ───▶│
 │◀───────── final (repeatable) │
 │── finish ──────────────────▶│   (key released)
 │◀─────────────── final … ────│
 │◀──────────────────── done ──│   (within 120 s after release)
 │                  process exits
```

| Situation | App handling |
|------|------------|
| No `ready` received within 10 seconds | Treated as "unreachable" (`unreachable`), and the process is ended |
| No `done` received within 120 seconds after `finish` is sent | Treated as "adapter failure", and the process is ended |
| The process exits before sending `done` | Treated as "adapter failure" |
| A line in standard output is not valid JSON, or the `type` is not recognized | An unrecognized `type` is ignored (to allow future extension); a line that is not valid JSON is treated as "adapter failure" |
| How the process is ended | First close standard input; if it has not exited after 2 seconds send `SIGTERM`, and if it still has not exited after another 2 seconds send `SIGKILL` |

- A single dictation lasts at most 10 minutes.
- When retrying from a record, the App starts a new process and resends the saved recording as the same message flow, at a speed faster than real time. The adapter must not assume audio always arrives at real-time speed.

## 4. Errors

| `error.code` | Prompt the user sees | Corresponding App error code |
|--------------|----------------|-----------------|
| `unauthorized` | The recognition service rejected the API Key; check in Settings | `CUSTOM_ASR_UNAUTHORIZED` |
| `quota` | The recognition service quota is used up or rate limited | `CUSTOM_ASR_QUOTA_EXCEEDED` |
| `unreachable` | Cannot reach the recognition service (recording saved) | `CUSTOM_ASR_UNREACHABLE` |
| `network` | Network unavailable (recording saved) | `CUSTOM_ASR_NETWORK_UNAVAILABLE` |
| `not-configured` | The recognition service is not configured yet; check in Settings | `CUSTOM_ASR_NOT_CONFIGURED` |
| `failed` or other values | Adapter recognition failed (recording saved) | `CUSTOM_ASR_COMMAND_FAILED` |

- `message` is only written to the log and not shown to the user, and **do not put the Key in it**.
- Before starting the process the App first checks the following situations, and when a problem is found pressing the dictation key reports the error directly:
  - The selected recognition plugin is disabled or uninstalled: `CUSTOM_ASR_PLUGIN_UNAVAILABLE` (it does not switch to the cloud).
  - The entry does not exist, is not executable, or the declared engine is not ready: `CUSTOM_ASR_COMMAND_UNAVAILABLE`.
  - The plugin's hosted configuration cannot be read: `CUSTOM_ASR_KEY_UNREADABLE`.
- On an error, as long as there is already a recording, the recording is saved and the user can retry from the record.

## 5. Key and configuration

- The plugin config item `apiKey` (type `secret`) is stored in the plugin's hosted configuration `~/.slashvibe/plugin-configs/<id>.json` (readable and writable only by the current user), and is passed to the adapter only through the environment variable `SLASHVIBE_API_KEY`; when not filled in, this variable is not set. It does not appear in command-line arguments, standard input or logs.
- The config item `model` is passed to the adapter as-is through `start.model`, and `endpoint` through `start.endpoint`; the App does not interpret them. The adapter can use `model` as a model name, a route name or anything else.
- Each recognition plugin has three switches in the App, "Screen context / OCR / Hotwords" (managed by the host, no need to declare them in the manifest). After the user turns one off, the App neither captures nor sends the corresponding content in this dictation: when hotwords are off `start.hotwords` is an empty array; when neither screen context nor OCR is available `contextPlanned` is `false` and no `context` is sent. The adapter does not need to read these three switches itself.
- The other config items (and the ones above) are all in the JSON file pointed to by the environment variable `SLASHVIBE_PLUGIN_CONFIG`, which the adapter can read itself. The adapter can also not use these at all and read some other configuration file or the keychain itself.
- A few other environment variables: `SLASHVIBE_ADAPTER_PROTOCOL=1`; `SLASHVIBE_PLUGIN_DATA` (the plugin's private data directory, kept after uninstall); `SLASHVIBE_PLUGIN_LANGUAGE` (the App UI language); and `PATH` (see section 6).

## 6. Runtime environment and security boundary

- The adapter runs as the current user, and the App has no sandbox, so it can access everything you can access in the terminal. **Only import plugins you wrote yourself or whose code you have reviewed.**
- The App only runs the recognition plugins already installed in the plugin directory and never downloads programs automatically.
- What you say is handed to the adapter as audio, hotwords are handed to it too, and if "Screen context" is on, the text on the screen is handed to it as well. Where the adapter sends this data is the responsibility of its author.
- `PATH` is the `PATH` the App obtains from your login shell (the App's own when it cannot be obtained), the same as device plugins, so tools installed by Homebrew and the like can generally be found by name. The interpreter declared in `engine` is resolved by the App as "the login shell's PATH → common install locations", and when the version is not satisfied the reason is shown in Plugin management.
- The working directory is not guaranteed to be any particular directory, so use absolute paths in the adapter.

## 7. Versions and compatibility

- **Version number**: the protocol version is in `start.version`, and there is also a copy in the environment variable `SLASHVIBE_ADAPTER_PROTOCOL`.
- **Only additions are allowed within v1**: new optional fields, new message types, new error codes. Both sides must ignore fields and message types they do not recognize.
- **The following changes must bump the major version**: modifying or deleting fields, changing the audio encoding, changing the meaning of `final` and `done`. When the major version is bumped, the App keeps compatibility with at least one previous version.
- When the adapter receives an unsupported version, it replies with `error` (`code` is `not-configured`) and then exits.

## 8. Example plugins

The examples are all in [`Examples/speech-plugins/`](../../../Examples/speech-plugins/); each is a plugin folder that can be imported directly, using only the Python 3.9 standard library, with the manifest declaring `"engine": {"type": "python", "version": "3.9"}`:

| Folder | What it connects to | How it adapts |
|--------|------------|----------|
| `doubao` | Doubao (Volcano Engine) large-model streaming recognition, representing a third-party streaming cloud service | Ships a minimal WebSocket client and sends and receives at the same time following Volcano Engine's binary frame protocol. The config item `model` is the route (`standard` or `agent-plan`, chosen from a dropdown), and `endpoint` can override the route address. When `contextPlanned` is `true`, the first frame waits up to 600 ms for `context`, and once received puts the screen text into Doubao's `dialog_ctx` |
| `openai-compatible` | OpenAI-compatible `/v1/audio/transcriptions` (OpenAI, Groq, a local whisper.cpp server and so on), representing a whole-utterance cloud service | Buffers audio first, and on each `pause` or `finish` packs the buffered segment into a WAV, uploads it to `endpoint`, then replies with one `final` |
| `whisper-cpp` | The local `whisper-cli`, fully offline | Segments the same way, calling the local command once per segment; the `whisper-cli` path is the custom config item `whisperCli`, read from `SLASHVIBE_PLUGIN_CONFIG` |
