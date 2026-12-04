# Voice session state machine matrix

This page describes `VoiceCaptureSessionRunner` as it is today: the six states, the handling of every event in every state, and how a failure becomes user-facing copy. The stop path, the failure classification (class A / class B) and the timeout budgets are in [Capture line and settlement semantics](capture-settlement.md) ([ADR 0006](../../adr/0006-dictation-capture-line-and-settlement.md)); this page does not repeat them.

## States and events

| State | Meaning |
|---|---|
| `idle` | No session |
| `preparing` | After key down: sign-in and network preflight, permission, capture start, focus target, caps, request assembly |
| `connecting` | `session.start` handshake |
| `recording` | Streaming audio |
| `finalizing` | The user has stopped (input ended, processing): drain the buffer, send finalize, wait for `closed` |
| `failed` | Failure. Details live in `SpeechFailure` and the snapshot's `userMessage` |

External events arrive from `VoiceSessionCoordinator`. The press and release of Screen KEY1 and of a Mac trigger produce `keyDown(source)` / `keyUp`. Confirm (KEY2 under the default keymap) and the overlay's ✓ produce `overlayStop`. Cancel (KEY3 under the default keymap) and the overlay's × produce `overlayCancel`.

Internal events are the runner's own receipts, all normalized into `VoiceCaptureSessionEvent`: `permissionDenied`, `captureStartFailed`, `capsLoaded`, `capsFailed`, `sessionStarted`, `sessionStreamMissing`, `sessionStartFailed`, `latchTimerFired`, `audioPumpEnded`, the server events (`serverFinal`, `serverPolishDone`, `serverError`, `serverClosed`, `serverStreamEnded`), `maxSessionDeadline`, `settleTimeout`, `recoveryTimeout`, `linkUnsatisfied`.

One more entry bypasses the event enum: `interrupt()`, called by `ScreenVoiceInputCoordinator.reset()`.

## Transition matrix

Three conventions:

- "Screen KEY1 pressed again" means Screen KEY1 is pressed again while a recording is active.
- "Cancel" has the same result in preparing, connecting, recording and finalizing: the generation advances, teardown runs, one `.cancelled` completion is emitted, and no dictation record is written.
- `interrupt()` has the same result in preparing, connecting and recording: **failed** with `.internalError`, attributed to the device.

### idle

- `keyDown` (any source) → **preparing**: `begin()` advances the generation, creates the session, and runs the sign-in and network preflight and then capture start (including the permission gate); Screen KEY1 starts the tap/hold timer; `runSession` starts.
- Every other event is a no-op.

### preparing

- `keyDown` (Screen KEY1 pressed again) / `keyUp` (hold already decided, or a Mac trigger) / `overlayStop` → **finalizing**: `endRequestedBeforeReady` is recorded, the microphone stops at once and finalizing is entered. The tutorial is the exception and keeps the delayed-stop path. When the stop arrives before capture start has completed (during the permission dialog or the start retry window), capture stops as soon as the start completes.
- `keyUp` (Screen KEY1, tap or hold not yet decided) → stays in preparing, decided as `.tap`.
- `permissionDenied` → **failed** `.permissionDenied`; `captureStartFailed` → **failed** `.internalError`.
- Class A preflight failure → **failed**, microphone not started. No network interface → `.networkUnavailable`, and local offline evidence is recorded. SlashVibe Cloud selected without local credentials → `.loginRequired`, prompt `voice.error.signInOrConnectSpeech`, 2.8 s dwell, no record.
- `capsFailed` → class B mark: recorded only; stays in preparing with no prompt, settled when the user stops.
- `capsLoaded`: stays in preparing → **connecting**; already in finalizing (user has stopped) → no-op, the handshake continues in the background.
- `latchTimerFired` → stays in preparing, decided as `.hold`.

### connecting

- `keyDown` (Screen KEY1 pressed again) / `keyUp` (hold already decided, or a Mac trigger) / `overlayStop` → **finalizing**: same as preparing.
- `keyUp` (Screen KEY1, not yet decided) → stays in connecting, decided as `.tap`.
- `sessionStarted` (stop not requested) → **recording**: commits the state and starts the audio pump.
- `sessionStarted` (stop requested) → stays in **finalizing**: starts the audio pump to drain the buffered audio, then `drainAndFinalize`, without going back to recording. The tutorial's delayed-stop path passes through recording briefly before wrapping up.
- `sessionStreamMissing` → **failed** `.internalError`.
- `sessionStartFailed`: user has stopped → **failed**, mapped from the error, settled at once; otherwise a class B mark: stays in connecting, settled when the user stops.
- `latchTimerFired` → stays in connecting, decided as `.hold`.

### recording

- `keyDown` (Screen KEY1 pressed again) / `keyUp` (hold already decided, or a Mac trigger) / `overlayStop` / `maxSessionDeadline` → **finalizing**: the settle watchdog starts on entry; then drain the buffer → send finalize → wait for wrap-up, all inside finalizing. With a class B mark already present, the session is not finalized toward a dead connection; the mark settles it directly: recognition interrupted → nothing is pasted, the partial text and the full recording are filed; connection failure → **failed**.
- `keyUp` (Screen KEY1, not yet decided) → stays in recording, decided as `.tap`; already `.tap` → no-op.
- `serverFinal` → stays in recording, accumulates `finalText` (segments joined by a space). `serverPolishDone` → stays in recording, overwrites the stored polish result.
- `serverError` (non-fatal) → stays in recording; only `WS_AUDIO_IDLE` shows a hint.
- `serverError` (fatal): `WS_NO_SPEECH` → **failed**, the microphone stops and the failure settles at once because the server has ruled sustained silence; others → class B mark, recording continues, settled when the user stops.
- `serverClosed` → stays in recording with the recognition-interrupted mark: no settlement, no microphone stop, no prompt; settled as recognition interrupted when the user stops.
- `serverStreamEnded` → class B mark (`.connectionFailed`), recording continues. The audio pump tolerates send failures chunk by chunk, so the recording side-channel stays intact.
- `audioPumpEnded`: `captureEndExpected` false → **failed** `.internalError`, attributed to the device; true → no-op, the drain is waiting for it.
- `latchTimerFired` → stays in recording, decided as `.hold`.

### finalizing

- The settle watchdog starts on entry; its budget covers draining, the finalize send and the whole wait for wrap-up. The finalize frame send has its own 5 s client budget, because `URLSessionWebSocketTask.send` is not bound by the URLSession timeout; on expiry the send is cancelled → **failed** `.connectionFailed`.
- `keyDown` / `keyUp` / `overlayStop` / `maxSessionDeadline` / `latchTimerFired` / `audioPumpEnded` → no-op. The tap/hold and maxSession timers are cancelled on entering finalizing.
- `serverFinal` / `serverPolishDone` → stays in finalizing, accumulates text.
- `serverError` (fatal) → **failed** `.server(code:message:)`; non-fatal → no-op.
- `serverClosed` → **idle**: the completion decision runs.
- `serverStreamEnded` → **failed** `.connectionFailed`.
- `settleTimeout` → **failed**, attributed by whether the finalize frame was delivered: not delivered (drain or send stuck on a dead link) → `.connectionFailed`; delivered but no wrap-up → `.finalizeTimeout`.
- `linkUnsatisfied` → **failed** `.networkUnavailable`: from entering finalizing the network path is probed every second; two consecutive unsatisfied results settle early. It is only a speed-up signal: NWPath cannot see an upstream black hole, and the timeout budgets remain the fallback. Nothing is probed during recording.

### failed

- `keyDown` (any source) → **preparing**: cancels `recoveryTask`, clears the session, `begin()`.
- `keyUp` / `overlayStop` → no-op.
- `overlayCancel` → **idle**: cancels `recoveryTask`, teardown; no second completion.
- `recoveryTimeout` → **idle**: clears the session, commits the idle snapshot. It fires after 1.4 s for most failures and 2.8 s for failures that need the user.

## Exception mapping

User-facing copy is not decided one to one by `SpeechFailure`. Failure settlement first hands the terminal state to `captureRunnerDidCompleteFailure`: it writes the dictation record, re-checks that the recording is on disk (the record is in the list, has playable audio, and the file exists), then picks copy by the save result and the attribution marks. Below, `*Saved` means two variants by save result: saved uses the `*Saved` variant, not saved the base variant; "fallback" means tier 7. Priority from high to low:

1. `.permissionDenied` → `microphonePermissionRequired`
2. `.loginRequired` (SlashVibe Cloud selected without local credentials, the class A preflight of `begin`, microphone not started) → `voice.error.signInOrConnectSpeech`; server `AUTH_*` (credentials present but rejected) → `voice.error.requiresLogin`
3. Speech recognition plugin errors (`CUSTOM_ASR_*`, see [custom-speech](custom-speech.md)) → `voice.error.custom*` / `voice.error.networkUnavailable(Saved)`
4. Device interrupt (`interrupt()`, or the audio pump ending abnormally) → `voice.error.deviceDisconnected(Saved)`
5. `.networkUnavailable` with local offline evidence (startup preflight NWPath unsatisfied, dead-link probe, `URLError.notConnectedToInternet`) → `voice.error.networkUnavailable(Saved)`; `.networkUnavailable` without evidence (link lost mid-session) goes to fallback
6. `WS_NO_SPEECH` → `voice.error.noAudioInput`
7. Fallback → `voice.error.recordingSaved` / `voice.error.internal`

Only `WS_NO_SPEECH` shows "No speech detected"; an empty capture does not rewrite the failure prompt. The 2.8 s dwell applies to `.loginRequired`, empty capture, `WS_NO_SPEECH` and recognition interrupted without playable audio; other failures use 1.4 s.

| Stage | Error | SpeechFailure | userMessage |
|---|---|---|---|
| Permission | Denied or not granted | `.permissionDenied` | `microphonePermissionRequired` |
| Capture start | `startCapture` throws | `.internalError` | Fallback |
| caps / handshake | `SpeechCapabilitiesError.server`, `SpeechSessionStartError.server` | `.server(code:message:)` | By code (rows below) |
| caps / handshake | `invalidResponse`, `.internalError` | `.internalError` | Fallback |
| caps / handshake | `AuthTokenError.notAuthenticated` | `.server(AUTH_UNAUTHORIZED)` | `voice.error.requiresLogin` |
| caps / handshake | `AuthTokenError.sessionInvalidated(code)` | `.server(code)`; `AUTH_REFRESH_INVALID` when the code is empty | The four `AUTH_*` codes → `voice.error.requiresLogin`; others → fallback |
| caps / handshake | `AuthTokenError.refreshFailed` | `.internalError` | Fallback |
| caps / handshake | `URLError.notConnectedToInternet` | `.networkUnavailable` (offline evidence recorded) | `voice.error.networkUnavailable(Saved)` |
| caps / handshake | `URLError.networkConnectionLost`, `dataNotAllowed` | `.networkUnavailable` (no evidence) | Fallback |
| caps / handshake | Other `URLError` (`cannotConnectToHost`, `cannotFindHost`, `dnsLookupFailed`, `timedOut`, etc.) | `.connectionFailed` | Fallback |
| Handshake | `SpeechSessionStartError` `connectionFailed` / `handshakeTimeout` / `connectionLost` / `closedBeforeOpened` | `.connectionFailed` | Fallback |
| Server | `error(fatal: true)` | `.server(code:message:)` | By code (rows below) |
| Server | `WS_NO_SPEECH` | `.server(WS_NO_SPEECH)` | `voice.error.noAudioInput` |
| Server | `AUTH_TOKEN_EXPIRED` / `AUTH_TOKEN_INVALID` / `AUTH_UNAUTHORIZED` / `AUTH_REFRESH_INVALID` | `.server(AUTH_*)` | `voice.error.requiresLogin` |
| Server | Any other code | `.server(code:message:)` | Fallback |
| Speech recognition plugin | `CUSTOM_ASR_*` (all 9) | `.server(CUSTOM_ASR_*)` | `voice.error.custom*` / `voice.error.networkUnavailable(Saved)` |
| Server | `error(fatal: false)` (`WS_AUDIO_IDLE`) | Does not fail | `voice.hint.audioIdle`, shown only while recording |
| Connection | Event stream ends without `closed` | `.connectionFailed` | Fallback |
| Audio pump | Pump ends while not draining | `.internalError` (attributed to the device) | `voice.error.deviceDisconnected(Saved)` |
| Device interrupt | `interrupt()` | `.internalError` (attributed to the device) | `voice.error.deviceDisconnected(Saved)` |
| Settlement | Timed from entering finalizing; covers drain, send and wait; budget = finalizeSettle + polish + margin | Finalize frame not delivered `.connectionFailed`; delivered `.finalizeTimeout` | Fallback |
| Finalize send | A single-frame send exceeds 5 s (client hard abort) | `.connectionFailed` | Fallback |
| Dead-link probe | Path unsatisfied 2 consecutive times during finalizing (probed every second, confirmed in about 2–3 s) | `.networkUnavailable` (offline evidence recorded) | `voice.error.networkUnavailable(Saved)` |
| Delivery | Clipboard write fails (`setString` returns false) | Completes with `.internalError` | `voice.error.clipboardWriteFailed` |
| Completion | Recording under 500 ms / `final.text` has no letter or digit / has text | None | No prompt / `voice.error.noAudioInput` (an "empty recording" record is stored too) / delivery outcome copy |

## Invariants

- `begin`, `cancel` and `fail` each advance the generation. `fail` advances it too so that events already queued after failed are not handled.
- After every `await`, revalidate: `isCurrent(gen)`, `session != nil`, and that the current state allows the event.
- finalizing is bounded. The settle watchdog starts on entry and covers draining, the finalize send and the wait for wrap-up, without depending on any single `await` returning; the finalize send has its own 5 s client budget; the dead-link probe can settle early, and the budget fallback is unchanged.
- finalize is ordered after all audio.
- The tap/hold latch is produced by Screen KEY1 (`PhysicalControlSourceKind.screen`) only; a keyUp from a Mac trigger ends the recording directly.
- `teardown` closes capture and the client, cancels `sessionTask`, `audioTask`, `latchTimerTask`, `maxSessionTask`, `settleTask`, `linkProbeTask` and `screenLineTask`, and clears the captured focus target. `recoveryTask` is started by fail and ended by a keyDown retry or a cancel in the failed state. Entering finalizing also cancels `latchTimerTask` and `maxSessionTask`.
- Every terminal state emits completion exactly once. Success and cancel go through `captureRunnerDidComplete(_:)`; failure goes through `captureRunnerDidCompleteFailure(_:)` and passes the save result back. A cancel after failed does not emit again.

## Failure retrieval seam

- At the terminal state the runner hands the full `VoiceSessionCompletion` to the coordinator. `VoiceSessionCoordinator` decides whether to pass it to `DictationSessionRecorder`: the tutorial and the Screen "Other" row do not pass it.
- On the failure path the runner waits for the result. `captureRunnerDidCompleteFailure` writes the record, re-checks that the recording is on disk, and returns a Boolean; the runner uses it to choose the "saved" or "not saved" prompt.
- Which terminal states are recorded, and with which status, is decided by `DictationHistoryCoordinator`; see [Dictation records](dictation-records.md).

## Related

- Depends on: [[adr/0006-dictation-capture-line-and-settlement]]
- Related: [[modules/VoiceInput/capture-settlement]]
- Related: [[modules/VoiceInput/audio-capture]]
- Related: [[modules/VoiceInput/text-delivery]]
- Related: [[modules/VoiceInput/dictation-records]]
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceCaptureSessionRunner.swift`
- Tests: `Tests/SlashVibeLogicTests/App/Voice/`
