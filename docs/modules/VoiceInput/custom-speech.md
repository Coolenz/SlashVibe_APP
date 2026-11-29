---
doc_type: design
status: active
project: slashvibe
module: VoiceInput
tags:
  - speech
  - open-source
---

# Speech recognition plugin: App-side implementation

The App does not integrate third-party recognition services. Recognition is delegated to the **speech recognition plugin**: the plugin package's manifest states `"kind": "speech-recognition"`, the entry point is an adapter, and the two sides communicate per [speech-adapter-protocol-v1](speech-adapter-protocol-v1.md). For the plugin's package format see [plugin-package-v1](../EmbeddedSystemIntegration/plugin-package-v1.md); the App-side routing and error handling are the rest of this document. The App is responsible only for a few things: recording, sending hints on pauses, writing the result to the input location or clipboard, and saving records and retrying.

- SlashVibe Cloud recognition (`CloudSpeechSessionStarter`, `/v1/speech/ws`) is the built-in option and the default; enabled recognition plugins are listed after it. The cloud is not a plugin.
- Recognition service is the same for the official build and the open-source build (`build_app.sh --oss`), and the cloud is gated only by login: when not logged in, the dropdown labels it "(login required)", and pressing the dictation key prompts to log in or connect a recognition plugin; recognition plugins do not require login.

For user-facing integration instructions see [custom-speech-guide](custom-speech-guide.md); the example plugins are in `Examples/speech-plugins/`.

## Pipeline and layering

| Layer | Content |
|----|------|
| Domain | `SpeechEngine` (`slashVibeCloud` / `plugin(id:)`, stored as `slashvibe-cloud` / `plugin:<id>`). `PluginKind`, `SpeechPluginConfigKey` (reserved config keys), `SpeechAPIKeyFormat`. `SpeechPluginLaunch` and the port `SpeechPluginLaunchSource`, error `SpeechPluginLaunchError`. `SpeechPluginErrorCode`. |
| Infrastructure | `Voice/SpeechPlugin/`:<br>• `SpeechPluginSessionStarter`: gets launch parameters via `SpeechPluginLaunchSource`, checks the entry is executable, then starts the process.<br>• `SpeechPluginSessionClient`: one process per dictation, running JSON Lines over standard input/output.<br>• `SpeechPauseSegmenter`: decides when to send the `pause` hint.<br>• `SpeechPluginCapabilitiesSource`: provides capabilities and timeouts locally.<br>`DevicePlugins/DevicePluginManifestReader` parses `kind`. |
| Application | `DevicePluginCoordinator`: recognition plugins are not handed to process management, phase `.onDemand`; implements `SpeechPluginLaunchSource` (engine resolution caches one run per declaration, a config read failure refuses to start, the Key goes into `SLASHVIBE_API_KEY`), and failure diagnostics are written to the plugin log via `appendNote`. `SpeechEngineRouter`: reads settings fresh on every `load` and `start`, and forwards to the cloud / plugin. `VoiceCaptureSessionRunner`: when the cloud pipeline is not logged in it reports `loginRequired`, the plugin pipeline skips the login gate, and maps error codes to the corresponding copy. Screen context (`sendASRContext`) keeps the runner's existing delivery logic. |
| App | Settings › Voice › Recognition service: the dropdown = the cloud (labeled "login required" when not logged in) + enabled recognition plugins; after a plugin is selected, its config form is shown below (`PluginConfigForm`, the same component and the same managed config as plugin management). The plugin management page gives recognition plugins a "Voice recognition" tag and removes the device-screen preview and restart. The screen-context switch is available in plugin mode, and the polish switch is greyed out. `SpeechComposition` does the wiring. |

In plugin mode the App currently runs only the recognition step: it does not pull the backend's capability config (capabilities and timeouts are given by local constants). Polish, scene awareness and second-pass recognition are features of the SlashVibe Cloud pipeline; the plugin pipeline has not wired up these steps yet, which does not mean a recognition plugin itself cannot do them. Screen context is handed to the adapter through the protocol's `context` message, and the adapter decides whether to use it; the Doubao plugin in the examples puts it into Doubao's `dialog_ctx`.

The App does not require login at launch ([browser-sign-in](../Auth/browser-sign-in.md)), and recognition plugins work without login; login affects only SlashVibe Cloud recognition.

## Process session (`SpeechPluginSessionClient`)

- **Start**: on `start` the process is launched and a `start` message is written; it **does not wait for `ready`**, and after the key press it enters recording immediately, with audio queued first. If no `ready` is received within 10 seconds, `CUSTOM_ASR_UNREACHABLE` is reported.
- **Uplink audio**:
  - Captured chunks are accumulated to about 100 ms before sending one `audio`. The device microphone produces 5 ms chunks, and sending chunk by chunk would accumulate encoding overhead.
  - The same audio is also fed to `SpeechPauseSegmenter`; at a cut point, all the accumulated audio is sent first, and then `pause`.
- **Writing**: done on a separate serial queue so it does not block the audio pump.
  - Audio backlogged for over 10 seconds is handled as "adapter recognition failed", so memory is not occupied indefinitely.
  - Standard input is set with `F_SETNOSIGPIPE`: when the adapter exits early, a write only returns EPIPE and does not make the App receive SIGPIPE and get killed.
- **Downlink**:
  - `final` is accumulated first, and on `done` it is concatenated per the rules of `SpeechPluginText` (a space is added when both sides are ASCII, and Chinese/Japanese text is joined directly), and then `final → utteranceEnded → closed` is emitted once. The runner always adds a space when concatenating multiple `final`, which would insert spaces into Chinese, so concatenation is done here uniformly.
  - `partial` is only counted.
  - Unknown `type` is ignored; a line that is not JSON is handled as a failure.
- **Ending the process**: first close standard input; if still alive after 2 seconds send `SIGTERM`, and if still alive after another 2 seconds send `SIGKILL`.
- **Standard error**: read in parallel with standard output, keeping only the last 600 bytes, written to the log on failure, so the adapter's progress output cannot fill memory.

### Pause hint

The cut-point rules live in `SpeechPauseSegmenter`, which produces the `pause` hint:

| Constant | Value | Rationale |
|------|----|------|
| Decision frame length | 20 ms | A common frame length for speech processing; the resolution for pause duration is sufficient |
| Segmenting pause | 700 ms | Pauses between words are mostly within 250 ms, hesitation within a sentence is about 300–600 ms, and sentence boundaries are usually above 600 ms; 700 ms is chosen so the cut point lands on a sentence boundary |
| Minimum segment | 4 s | A segment that is too short lacks context, and Whisper-type models are more likely to misrecognize or invent text |
| Voice decision | 12 dB above the noise floor, and not below −50 dBFS | Can cover the fluctuation of steady noise; with digital silence, it will not treat extremely faint noise as voice |
| Noise floor | Starts at −70 dBFS, rising at most 0.05 dB per frame (about 2.5 dB/s) | Voice can be detected even when speaking right at the start; in a very noisy environment it just cuts fewer segments in the first few seconds and will not swallow voice |

It cuts only when "voice has been present, the pause is long enough, and the segment is long enough", and never forcibly cuts in the middle of speech.

## Failures and error codes

No automatic retry; whether to retry is up to the adapter itself. On error it sends a fatal `error` and ends the process. If recording is still in progress at the time of the error, the dictation flow only records the failure, recording continues and is saved in full, the error is reported after the key is released, and the user can retry from the record; the retry likewise chooses the pipeline by the current settings. The wrap-up budget is 130 seconds, i.e. the 120-second limit for `done` plus 10 seconds.

| Situation | Error code | What the user sees |
|------|--------|----------|
| The selected recognition plugin is disabled or uninstalled (reported when the session opens; no switch to the cloud) | `CUSTOM_ASR_PLUGIN_UNAVAILABLE` | The selected recognition plugin is disabled; go to Settings to choose a recognition service |
| The adapter reports `not-configured` | `CUSTOM_ASR_NOT_CONFIGURED` | The recognition service is not configured yet; go to Settings to check |
| The plugin's managed config cannot be read (reported when the session opens) | `CUSTOM_ASR_KEY_UNREADABLE` | Cannot read the recognition plugin's config; go to Plugin Management to check |
| The entry does not exist or is not executable, the declared engine is not ready, or launch failed (reported when the session opens) | `CUSTOM_ASR_COMMAND_UNAVAILABLE` | The recognition plugin cannot run; go to Plugin Management to check |
| No `ready` within 10 seconds; the adapter reports `unreachable` | `CUSTOM_ASR_UNREACHABLE` | Cannot reach the recognition service you set (recording saved) |
| The adapter reports `network` | `CUSTOM_ASR_NETWORK_UNAVAILABLE` | Network unavailable (recording saved) |
| The adapter reports `unauthorized` | `CUSTOM_ASR_UNAUTHORIZED` | The recognition service rejected the API Key; go to Settings to check |
| The adapter reports `quota` | `CUSTOM_ASR_QUOTA_EXCEEDED` | The recognition service quota is exhausted or rate-limited |
| Exit without replying `done`, output is not JSON, no `done` within 120 seconds, write backlog, reports `failed` or another unknown code | `CUSTOM_ASR_COMMAND_FAILED` | Recognition plugin failed to recognize (recording saved) |
| Recognition result is empty | None | Reuse "no sound heard" |

## API Key and config storage

- The Key is the recognition plugin's `apiKey` config item (`secret` type), stored together with the plugin's other config in the plugin managed config `~/.slashvibe/plugin-configs/<id>.json` (directory 0700, file 0600); plugin management and the settings page read and write the same copy. It is passed to the adapter only via the environment variable `SLASHVIBE_API_KEY`, and does not appear in command-line arguments, standard input or logs.
- Leading and trailing whitespace is trimmed before saving, and a Key containing invisible or non-ASCII characters is rejected (`SpeechAPIKeyFormat`, e.g. the `ß` typed by accidentally pressing Option+S in a masked input box).
- When the managed file cannot be read, the form marks the read failure, `CUSTOM_ASR_KEY_UNREADABLE` is reported when the session opens, and **it is not treated as an empty Key and used anyway**.
- Keychain entries under the account `speech.custom.*.apiKey` are not read by the App and not actively deleted; `Scripts/dev/reset_first_launch.sh` clears them.

## Settings decoding

- A `speechEngineID` value that does not name a plugin (removed platform protocols, empty strings) decodes to the cloud engine.
- The `customSpeechConfigs` and `customSpeechSegmentedUpload` keys are ignored on decoding.

## Follow-ups

- Protocol v1.1: add a "connect to a WebSocket address" transport, with identical messages.
- Polish after recognition: plugin mode currently has no polish.
- Rename the `DevicePlugin*` family to `Plugin*` (the types are no longer only device plugins), as a separate refactor.
