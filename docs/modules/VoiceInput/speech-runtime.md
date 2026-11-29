---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: VoiceInput
tags:
  - speech-runtime
  - transcription
  - macos
  - websocket
  - audio
---

# Voice runtime

## Current implementation

In SlashVibe's voice runtime the Mac app holds the full business state. Hardware, shortcuts, and on-screen buttons only produce `HardwareEvent`; `VoiceSessionCoordinator` maps events to recording, window switch, or Enter intents and delegates the single push-to-talk lifecycle to `VoiceCaptureSessionRunner`, keeping only the `@Published` state projection (`VoiceSessionSnapshot`) and the audio level window itself.

The backend is the three `slashvibe_server` services (same gateway domain, routed by path `/v1/{speech,auth,user}/`; see [`BackendEndpointConfiguration`](../../../Sources/SlashVibeInfrastructure/HostEnvironment/BackendEndpointConfiguration.swift)):

- **speech-api**: `GET /v1/speech/capabilities` (ASR/polish capabilities and 7-dimension timeouts) + `GET /v1/speech/scene-rules` (scene rules; bundled JSON is the fallback) + WebSocket `/v1/speech/ws` (real-time ASR + polish).
- **auth (QAS is served by dev-auth-api)**: `POST /v1/auth/refresh`. Sign-in uses the draft browser flow (`/v1/auth/authorize`, `/v1/auth/token`); see [Browser sign-in](../Auth/browser-sign-in.md).
- **user-api**: `GET /v1/user/me`.

Active voice path:

- **ASR**: `CloudSpeechSessionStarter` (WS handshake: Bearer + `session.start` → wait for `opened`) → `CloudSpeechSessionClient` (event stream + binary PCM upstream).
- **Polish**: completed inside the server-side ASR session (the `session.start.polish` object carries `provider/model` and produces `polishDone`); the client has no separate polish call. For the full wire sequence and fields see the [ASR and polish WebSocket protocol](speech-websocket-protocol.md); for the scene context algorithm see [scene routing](scene-routing.md).
- **Capability discovery**: `SpeechCapabilitiesClient` (15 min TTL cache + `invalidate()` for active invalidation: it only clears the in-memory cache and triggers no network, and the next `load()` forces a fresh fetch; wiring points = successful sign-in / cold start with an existing session and app returning to the foreground), the sole source of the settings page options and the runner's session parameters.
- **Authentication**: `SlashVibeAuthSession` (JWT access/refresh dual tokens, automatic refresh 60 s before expiry) + `AuthenticatedURLSession` (unified Bearer and 401 retry for HTTP/WS); see [backend auth surface](../Auth/backend-auth.md).
- **Settings**: `SpeechSettingsSnapshot` is projected into the `VoiceInputSettings` consumed by the runner; the model, per-scene style tier, and context switches are all resolved by `SpeechSessionRequestBuilder` together with capabilities, and the wire does not read the settings store directly.

## Source of truth and boundaries

The only session source of truth is `VoiceSessionCoordinator`'s `@Published snapshot: VoiceSessionSnapshot`; the internal source of truth of a single recording is held by `VoiceCaptureSessionRunner`:

- `VoiceCaptureSession`: the internal source of truth of one push-to-talk (source, state, pushToTalkMode, startedAt, result).
- `VoiceSessionState`: 6 states (`idle` / `preparing` / `connecting` / `recording` / `finalizing` / `failed`); failure details go through `SpeechFailure` + snapshot `userMessage` and do not enter the state enum.
- `PushToTalkMode`: tap/hold latch dedicated to the board KEY1 source; KEY2 down confirms and wraps up, KEY3 down cancels; macOS's own triggers (right Command / shortcut / on-screen button) have no latch, and key up ends it.
- `VoiceSessionSnapshot`: the outward projection (state + pushToTalkMode + transient `UserFacingMessage`).
- `VoiceTranscriptResult`: `{original, polished}`; `VoiceCompletionDecider` produces a `Decision` (<500 ms discard / empty text discard / paste delivery / fill back the Screen's Other row), and the paste delivery result `TranscriptDeliveryOutcome` (`pasted` / `copiedToClipboard`); the Other row is filled back with the original text, requests no polish, and writes no history or usage.

`SlashVibeApplication` does not depend directly on macOS APIs or network SDKs, only on `SlashVibeDomain` protocols; concrete capabilities are injected by `SlashVibeInfrastructure` and `SlashVibeApp`.

## Transition rules (edge cases)

`VoiceCaptureSessionRunner` is organized as event normalization + a single `transition(from:)`; the full transition matrix is in [voice-session-state.md](voice-session-state.md). Edge-case rulings:

- `fail` also advances the generation, to prevent handling already-queued events after failed.
- `finalizing + serverClosed` goes through the completion decision; `recording + serverClosed` only marks recognition interrupted (settled at stop, no text pasted).
- A non-fatal `WS_AUDIO_IDLE` is shown only in recording; ignored in finalizing.
- Cancel from failed explicitly cancels `recoveryTask`.
- `sessionStarted(endRequestedBeforeReady: true)` stays in finalizing and does not bounce back to recording (it already entered finalizing at stop); the tutorial's delayed-mic-stop path still briefly passes through recording before wrapping up.
- keyDown retry from failed cancels `recoveryTask`.
- `failed + overlayCancel` only returns to idle and does not emit a second completion.
- On entering finalizing, cancel `latchTimerTask` / `maxSessionTask`.

## Audio capture and sampling (rate conversion)

Capture and conversion are centralized in [`SystemMicCaptureSource`](../../../Sources/SlashVibeInfrastructure/Voice/Audio/SystemMicCaptureSource.swift); the chain is "device native format → mono float → target sample rate Int16":

1. **Device selection**: if an input device was chosen in settings (`AudioInputSettingsStore.preferredDeviceUID`) it is used, otherwise the system default input. The default path **does not rebind** (inputNode follows the system default device); only when the expected device UID differs from the current binding is `AudioUnitSetProperty(kAudioOutputUnitProperty_CurrentDevice)` bound once.
2. **tap**: `engine.inputNode` installs a tap in the **device native format** (`bufferSize: 1024` frames). Bluetooth HFP devices are natively 16 kHz (1024 frames ≈ 64 ms/block), and built-in mics / virtual devices are usually 48 kHz (≈ 21 ms/block).
3. **Processing** (tap callback → dedicated serial `processingQueue`): copy buffer → `downmixToMonoFloat32` (native rate, mono) → `AVAudioConverter` converts to the target format: **Int16, mono, `settings.sampleRate`** (three tiers 16 k / 48 k / 44.1 k, consistent with the caps `sampleRates`).
4. **Emitting chunks**: the converted s16le bytes are wrapped as `AudioChunk` (3200 bytes per chunk at 16 kHz) and enter an `AsyncThrowingStream`; the same int16 samples compute RMS/peak → `AudioLevelSample` → `audioLevels` stream → coordinator level window (24 samples, 50 ms throttle) → overlay waveform.
5. **Declaration consistency**: the `sampleRate` of `session.start` and the conversion target are taken from the **same** `settings.sampleRate` and must share a source (for the consequences of a mismatch and troubleshooting clues see the mac-audio-capture pitfalls).

Upstream pacing and send order:

- **Capture first**: key down is `startCapture`; during the WS handshake there is no consumer, and audio queues in the stream's internal buffer (no loss).
- **Audio pump**: started after `opened`, `nonisolated` (global executor), sending chunk by chunk straight to the `CloudSpeechSessionClient` actor (binary frames), **not scheduled through the main actor** (a busy main actor slows per-chunk sending; see the mac-audio-capture pitfalls for details).
- **Drain wrap-up**: `requestEnd` = stop capture (the stream ends naturally) → wait for the pump to send all buffered chunks → only then send `session.finalize`. The finalize semantics are "all audio has been delivered", and the server ignores late audio during wrap-up.

## Client orchestration

`HardwareEventSource` produces only start, stop, and cancel intents. The runner first passes the permission gate and starts capture, then concurrently captures focus, loads capabilities, and resolves `SpeechSessionRequest`; after the WebSocket `opened` it starts the audio pump. On stop it drains audio and then finalizes, keeps consuming events until the server `closed`, and only then hands over to `VoiceCompletionDecider`. The full order of cross-end events, conditional branches, and timeout semantics are described uniformly in the [ASR and polish WebSocket protocol](speech-websocket-protocol.md).

### Construction dependencies

```mermaid
flowchart TB
  VSC[VoiceSessionCoordinator]
  VCR[VoiceCaptureSessionRunner]
  VSC --> HW[HardwareEventSource]
  VSC --> VCR
  VCR --> AI[AudioInputSource]
  VCR --> CAP[SpeechCapabilitiesSource]
  VCR --> ST[SpeechSessionStarter]
  VCR --> CP[VoiceCompletionDecider]
  VSC --> TP[TranscriptPublishPort]
  ST -.->|created per session| C[CloudSpeechSessionClient]
```

## Cross-module fields and events

- `HardwareEvent`: `source` + `kind` + `occurredAt`, the minimal event by which hardware and shortcuts enter the application layer.
- `VoiceInputSettings`: `polishEnabled` / `language?` / `sampleRate` / `asrModel?` / `polishModel?` (nil = not sent upstream, and the server falls back to the first item of its configuration, consistent with the first item of that capability's list in capabilities; no model ID is hardcoded at ship time; term-extraction selection is not sent upstream and the server falls back to the first term-extraction item in caps) / `scenePolishEnabled` / `polishStyleLevelByScene` (per-scene output style tier, including structured; a missing key = the official tier) / `useAXApplicationContext` / `useScreenOCRContext` (two independent context privacy switches, effective in all scenes with no AI special case: one AX capture feeds both `context.asr` recognition enhancement and the polish context; OCR feeds the polish merge lines and the AX-empty fallback of `context.asr` — within a 2.5s budget from capture start, with a relaxed top-up send at key-up; capture looks only at this switch and is decoupled from the polish chain).
- `SpeechSessionRequest` / `SpeechEvent`: the Domain mirror of the WebSocket up/down directions; fields and default semantics are maintained only in the [protocol overview](speech-websocket-protocol.md).
- `SpeechFailure`: `networkUnavailable` / `connectionFailed` / `permissionDenied` / `server(code:message:)` / `internalError` / `finalizeTimeout`, mapped to the snapshot `userMessage`.
- `TranscriptDeliveryOutcome`: `pasted` / `copiedToClipboard`.
- `SpeechCapabilities` / `SpeechTimeouts`: capabilities and 7-dimension timeouts (ms on the wire, decoded to `Duration`).

## Exceptions and fallbacks

The full mapping of error → `SpeechFailure` → user copy uses section 3 of [voice-session-state.md](voice-session-state.md) as the single mapping table; this section records only behavior semantics beyond the mapping:

- A failure is a brief outcome: it automatically returns to `idle` after about 1.4 s ("No speech detected, please check the microphone" requires user action and stays 2.8 s); during that time the user can press again or cancel to start over.
- Empty capture (the audio pump started but 0 bytes throughout, e.g. a missing input source) uses the same scope as `WS_NO_SPEECH`, and the header shell records an "empty recording" entry (see [dictation-records](dictation-records.md)).
- A polish failure does not block publishing: the server carries the original-text fallback result with `polishDone.status=failed`; a non-fatal `WS_AUDIO_IDLE` lets the session continue. For the full error code table see the [protocol overview](speech-websocket-protocol.md).
- A publish failure records `TranscriptDeliveryOutcome.copiedToClipboard` (the clipboard has been written).

## Transcript insertion (single-write)

Text delivery to external apps is done by `FocusedTextTranscriptPublisher`, and the contract is that **one publish writes the target field at most once**:

1. The default strategy (`keepsTranscriptInClipboardHistory=false` and AX trust present) first snapshots the current clipboard, then writes the final text and attaches the `org.nspasteboard.TransientType` transient marker (the nspasteboard.org convention; measured on macOS 26, the focused clipboard history respects it on both the copy and paste paths — the transcript does not enter history). **The marker must land on the pasteboard before the text, and no calls that may yield, such as reading settings, may be inserted between the two steps**: an event-driven listener samples at the instant changeCount changes and would catch a gap of "content present, marker absent" (measured to be recorded in history).
2. No Accessibility trust → return `.copiedToClipboard` (product fallback; it does not pretend to have pasted; the transcript stays on the clipboard for manual paste).
3. With trust → focus gate: when the target app is already frontmost (frontmost pid == captured pid), skip activation and window restore and deliver a session-wide HID `CGEvent` Cmd+V **once** directly; only when focus has drifted, activate + window raise (no element-level AXPress/AXFocus) and then deliver.
4. Cmd+V delivery fails → the clipboard already has the text, return `.copiedToClipboard`.
5. A successful Cmd+V delivery only means the event has entered the system queue, not that the target app has consumed the clipboard. The snapshot content is restored only after AX landing confirmation succeeds, and the restore write likewise carries the transient marker (the restore is not treated as a new copy by history tools, and the old content's timestamp/ordering is unchanged); the confirmation condition is "baseline and new value both read successfully + value changed + the new value contains the full transcript" (up to 800ms) — any single AX read failure (a transient failure of a busy Electron app) is always treated as not consumed, and a value change that does not contain the transcript (unrelated changes such as dashboard streaming refresh) also does not count as consumed; with no AX probe or on confirmation timeout, the restore is skipped and the final text is kept, to avoid an app that handles the event late pasting the old content. Landing confirmation only decides whether to restore the clipboard, not the delivery result: a successful Cmd+V delivery returns `.pasted` (targets such as browser web inputs, Electron, and terminals cannot read the AX value, so confirmation necessarily fails, and prompting a manual paste on that basis would falsely report on text that was already inserted). This confirmation does not depend on whether clipboard history is enabled. Duplicate delivery suppression keeps the original delivery result.

Focus capture at recording start (`captureCurrentTarget`) is kept and used to activate the original target at publish time; the recording overlay itself is non-activating. When the system focus captured at key-down belongs to this app, the self-app target is ignored and the previous external app is used instead (the app's own UI is not within the dictation delivery scope).

Forbidden: writing via AX `SetAttributeValue` and then falling through to paste, or pasting failing and then writing via AX — such fallbacks make the same text appear in two places.

## Current constraints

- The Mac app is the business source of truth for the voice session; the device side must not maintain an independent voice state machine.
- The application-layer state machine depends on injected protocols and should not add imports of `SlashVibeInfrastructure`.
- The hardware protocol and `HardwareEvent` mapping stay unchanged; dictation triggered by the Screen voice key is forced by `SwitchableAudioInputSource` to use the V6 UAC2 microphone, and a start failure does not switch to the Mac's microphone; the runner still follows the order target capture → hardware audio route prepare → permission → start capture.
- Voice chain authentication is handled uniformly by `SlashVibeAuthSession` + `AuthenticatedURLSession`, and the runner / coordinator are unaware of credentials.

## Module boundaries

- The ASR/polish providers and model lists are not built into the client and are all delivered by capabilities; the voice chain has no local model components.

## Related

- Related: [[modules/Auth/backend-auth]]
- Related: [[modules/VoiceInput/speech-websocket-protocol]]
- Related: [[modules/VoiceInput/capture-settlement]]
- Related: [[modules/EmbeddedSystemIntegration/overview#Hardware bridge]]
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceSessionCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceCaptureSessionRunner.swift`
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceCompletionDecider.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/SystemMicCaptureSource.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/CloudSpeechSessionStarter.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/CloudSpeechSessionClient.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/SpeechCapabilitiesClient.swift`
- Implemented by: `Sources/SlashVibeApp/Composition/SpeechComposition.swift`
- Implemented by: `Sources/SlashVibeApp/Stores/SpeechSettingsStore.swift`

## Text delivery result and clipboard hint

`TranscriptDeliveryOutcome` distinguishes pasting into the target input field, direct write into the app's own input field, successful clipboard write, and failed clipboard write. When the system clipboard write returns failure, the paste shortcut must not be sent and delivery must not be reported as successful; the recording is kept and a copy error is shown.

If only the copy succeeds, the voice overlay transitions from the processing ring to a clipboard capsule, showing the copy result and a Command + V keycap, and the full hint stays for 3 seconds; when polish fails but the original text has been copied, it explicitly shows "Transcript copied, polish not completed". A successful write into the input field still shows the normal completion state. A new recording clears the previous display phase and dismissal timer, and the panel is non-activating and receives no mouse events, so switching apps and pasting are unaffected.
