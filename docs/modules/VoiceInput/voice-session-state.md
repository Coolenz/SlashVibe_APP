---
doc_type: architecture
status: accepted
project: slashvibe
scope: voice-session
module: VoiceInput
tags:
  - speech-runtime
  - voice
  - state-machine
---

# Voice session state machine matrix

> Current behavior contract. Edge-case transition rulings are in the "Transition rules" section of [speech-runtime](speech-runtime.md).
>
> The stop path and failure settlement follow [Capture line and settlement semantics](capture-settlement.md) ([ADR 0006](../../adr/0006-dictation-capture-line-and-settlement.md)): finalizing entry condition = the user has stopped, a keyUp from any source stops the microphone immediately (tutorial exception), A/B failure classification (class B marks defer settlement), closed has two roles, noSpeech settles immediately.

## 1. States and events

| State | Meaning |
|------|------|
| `idle` | No session |
| `preparing` | After key down: permission gate, start capture, capture target, caps, assemble request |
| `connecting` | WS handshake |
| `recording` | Streaming audio |
| `finalizing` | The user has stopped (input ended, processing): drain the buffer, finalize, then wait for closed |
| `failed` | Failure (details in `SpeechFailure` + `userMessage`) |

Events: external = `keyDown(board)`, `keyDown(macOS)`, `keyUp`, `overlayStop`, `overlayCancel`.
Internal = `permissionDenied`, `captureStartFailed`, `capsLoaded`, `capsFailed`, `sessionStarted`, `sessionStreamMissing`, `sessionStartFailed`, `latchTimerFired`, `audioPumpEnded`, server events (`serverFinal`/`serverPolishDone`/`serverError(fatal|nonFatal)`/`serverClosed`/`serverStreamEnded`), `maxSessionDeadline`, `settleTimeout`, `recoveryTimeout`, `linkUnsatisfied` (the network path stays unsatisfied during finalizing, a dead-link probe hint).

## 2. Transition matrix

### idle
- `keyDown(any)` → **preparing**: begin(), gen += 1, create session, permission gate, startCapture, start latch if board, start runSession.
- Others are no-ops.

### preparing
- `keyDown(board, same source)` / `keyUp`(board `.hold` / macOS) / `overlayStop` → **finalizing**: `endRequestedBeforeReady`, stop the microphone immediately and enter finalizing (tutorial exception: keep the old delayed-stop path). When the stop precedes completion of startup (inside the permission dialog / startup retry window), it stops as soon as startup completes.
- `keyUp`(board, pushToTalkMode nil) → preparing + `.tap`.
- `overlayCancel` → **idle**: gen += 1, teardown, completion nil.
- `permissionDenied` → **failed** `.permissionDenied`; `captureStartFailed` → **failed** `.internalError`.
- Class A preflight fails (no network interface) → **failed** `.networkUnavailable` (local offline evidence), no microphone start; no local credentials → no microphone start, completes directly as `.cancelled` (no hint, no record).
- `capsFailed` → class B mark: stay in preparing, quiet; settle on stop (see the finalizing row).
- `capsLoaded`: preparing → **connecting**; finalizing (stop already expressed) → no-op, the handshake continues in the background.
- `latchTimerFired` → preparing + `.hold`.
- Others are no-ops.

### connecting
- `keyDown(board, same source)` / `keyUp`(board `.hold` / macOS) / `overlayStop` → **finalizing**: `endRequestedBeforeReady`, stop the microphone immediately (tutorial exception as above).
- `keyUp`(board, pushToTalkMode nil) → connecting + `.tap`.
- `overlayCancel` → **idle**: gen += 1, teardown, completion nil.
- `sessionStarted`(flag false) → **recording**: commit + startAudioPump.
- `sessionStarted`(flag true) → stay **finalizing**: start the pump to drain buffered audio → drainAndFinalize, without bouncing back to recording (the tutorial's delayed stop path still passes through recording briefly before wrapping up).
- `sessionStreamMissing` → **failed** `.internalError`.
- `sessionStartFailed` → if the user has stopped (finalizing) → **failed** mapped, settled immediately; otherwise class B mark: stay in connecting, quiet, settle on stop.
- `latchTimerFired` → connecting + `.hold`.
- Others are no-ops.

### recording
- `keyDown(board, same source)` / `keyUp`(board `.hold` / macOS) / `overlayStop` / `maxSessionDeadline` → **finalizing** (stopping commits finalizing and arms the settle watchdog; then drain the buffer → send finalize → wait for wrap-up, all within the finalizing state). When a class B mark already exists (recognition interrupted / connection failed), it does not wrap up toward a dead session and settles directly by the mark: recognition interrupted → no text pasted, first-half text + full recording filed; failure → `failed` mapped.
- `keyUp`(board, pushToTalkMode nil) → recording + `.tap`; `.tap` → no-op.
- `overlayCancel` → **idle**: gen += 1, teardown, completion nil.
- `serverFinal` / `serverPolishDone` → recording, accumulate text.
- `serverError(nonFatal)` → recording, show a hint only for `WS_AUDIO_IDLE`.
- `serverError(fatal)`: `WS_NO_SPEECH` → **failed** (stop the microphone and settle immediately — the server has proven sustained silence); others → class B mark, recording continues, quiet, settle on stop.
- `serverClosed` → recording + recognition-interrupted mark (no settlement, no microphone stop, no hint); when the user stops, it settles with the recognition-interrupted outcome.
- `serverStreamEnded` → class B mark, recording continues (the pump tolerates dead connections chunk by chunk, and the recording bypass is not cut), settle on stop.
- `audioPumpEnded`: captureEndExpected false → **failed** `.internalError`; true → no-op (drain already awaited).
- `latchTimerFired` → recording + `.hold`.
- Others are no-ops.

### finalizing
- The settle watchdog is armed on entry (the budget covers drain + finalize send + the whole wait for wrap-up); sending the finalize frame is additionally hard-aborted by a 5s client budget (`URLSessionWebSocketTask.send` is not bound by the URLSession timeout and must be set separately), and on timeout the send is cancelled → **failed** `.connectionFailed`.
- `keyDown` / `keyUp` / `overlayStop` / `maxSessionDeadline` / `latchTimerFired` / `audioPumpEnded` → no-op (the latch/maxSession timers are cancelled on entering finalizing).
- `overlayCancel` → **idle**: gen += 1, teardown, completion nil.
- `serverFinal` / `serverPolishDone` → finalizing, accumulate text.
- `serverError(fatal)` → **failed** `.server`; `serverError(nonFatal)` → no-op (Q3).
- `serverClosed` → **idle**: completion decision.
- `serverStreamEnded` → **failed** `.connectionFailed`.
- `settleTimeout` → **failed**, with attribution split two ways: the finalize frame was not delivered (drain/send stuck on a dead link) → `.connectionFailed`; delivered but no wrap-up arrives → `.finalizeTimeout`.
- `linkUnsatisfied` → **failed** `.networkUnavailable`: the dead-link probe (polling from entering finalizing, confirmed by 2 consecutive unsatisfied) settles early. A hint signal — NWPath cannot see an upstream black hole, and the timeout budgets remain the fallback; no probing during the recording phase.

### failed
- `keyDown(any)` → **preparing**: cancel recoveryTask, session=nil, begin.
- `keyUp` / `overlayStop` → no-op.
- `overlayCancel` → **idle**: cancel recoveryTask, teardown; **does not emit a second completion (Q8)**.
- `recoveryTimeout` → **idle**: session=nil, commitIdle.

## 3. Exception mapping

Failure copy is not decided one to one by SpeechFailure. Failure settlement first hands the terminal state to `captureRunnerDidCompleteFailure`: it writes the dictation record, re-checks that the audio is on disk (the record is in the snapshot + has playable audio + the file exists), then picks a tier by the save result and attribution marks. In the table below, the `*Saved` notation means split two ways by save result (saved uses the `*Saved` variant, not saved uses the base variant); "fallback" means tier 6. Tier priority from high to low:

1. `.permissionDenied` → `microphonePermissionRequired`
2. `.loginRequired` (the official cloud is selected and there are no local credentials, the class A preflight of begin, no microphone start) → `voice.error.signInOrConnectSpeech`; server `AUTH_*` (credentials present but rejected) → `voice.error.requiresLogin`
3. Device interrupt disconnect (embedded disconnect interrupt, audio pump ended abnormally) → `voice.error.deviceDisconnected(Saved)`
4. `.networkUnavailable` with local offline evidence (startup preflight NWPath unsatisfied, dead-link probe, `URLError.notConnectedToInternet`) → `voice.error.networkUnavailable(Saved)`; a `.networkUnavailable` without evidence (link lost mid-session) goes to fallback
5. `WS_NO_SPEECH` verdict → `voice.error.noAudioInput`
6. Fallback → `voice.error.recordingSaved` / `voice.error.internal`

Empty capture does not override the failure hint to a microphone check; only the `WS_NO_SPEECH` verdict shows "No speech detected"; the long 2.8s dwell of the failure hint is decided by empty capture or NO_SPEECH, and other failures use 1.4s.

| Phase | Error | SpeechFailure | userMessage |
|------|------|---------------|-------------|
| Permission gate | denied / not granted | `.permissionDenied` | `microphonePermissionRequired` |
| Capture start | startCapture throws | `.internalError` | Fallback |
| caps/handshake | `SpeechCapabilitiesError.server` / `SpeechSessionStartError.server` | `.server(code:message:)` | Mapped by code (below) |
| caps/handshake | `invalidResponse` / `.internalError` | `.internalError` | Fallback |
| caps/handshake | `AuthTokenError.notAuthenticated` | `.server(AUTH_UNAUTHORIZED)` | `voice.error.requiresLogin` |
| caps/handshake | `AuthTokenError.sessionInvalidated` | `.server(AUTH_REFRESH_INVALID)` | `voice.error.requiresLogin` |
| caps/handshake | `AuthTokenError.refreshFailed` | `.internalError` | Fallback |
| caps/handshake | `URLError.notConnectedToInternet` | `.networkUnavailable` (offline evidence set) | `voice.error.networkUnavailable(Saved)` |
| caps/handshake | `URLError.networkConnectionLost` / `dataNotAllowed` | `.networkUnavailable` (no evidence) | Fallback |
| caps/handshake | Other `URLError` (`cannotConnectToHost` / `dnsLookupFailed` / `timedOut`, etc.) | `.connectionFailed` | Fallback |
| Handshake | `SpeechSessionStartError.connectionFailed/handshakeTimeout/connectionLost/closedBeforeOpened` | `.connectionFailed` | Fallback |
| Server | `error(fatal: true)` | `.server(code:message:)` | Mapped by code (below) |
| Server | `WS_NO_SPEECH` | `.server(WS_NO_SPEECH)` | `voice.error.noAudioInput` |
| Server | `AUTH_TOKEN_EXPIRED` / `AUTH_TOKEN_INVALID` / `AUTH_UNAUTHORIZED` / `AUTH_REFRESH_INVALID` | `.server(AUTH_*)` | `voice.error.requiresLogin` |
| Server | `transport` (transport layer disconnected mid-session) | `.server(transport)` | Fallback |
| Server | `WS_ASR_UPSTREAM` (the server cannot reach the upstream ASR) | `.server(WS_ASR_UPSTREAM)` | Fallback |
| Server | `WS_FIRST_AUDIO_TIMEOUT` (the server did not receive the first audio packet) | `.server(WS_FIRST_AUDIO_TIMEOUT)` | Fallback |
| Server | Other codes | `.server(code:message:)` | Fallback |
| Server | `error(fatal: false)` (WS_AUDIO_IDLE) | Does not fail | Shows `voice.hint.audioIdle` only while recording |
| Connection | Event stream ends without closed | `.connectionFailed` | Fallback |
| Audio pump | Pump ends while not draining | `.internalError` (attributed to the device) | `voice.error.deviceDisconnected(Saved)` |
| settle | Timing starts on entering finalizing (covering drain + send + wait); budget = finalizeSettle + polish + margin (the sum of the two wrap-up windows from the same source as caps) | Attribution split two ways: finalize frame not delivered `.connectionFailed` / delivered `.finalizeTimeout` | Fallback |
| finalize send | A single-frame send exceeds 5s (client hard abort; WS send is not bound by the URLSession timeout) | `.connectionFailed` | Fallback |
| Dead-link probe | The path is unsatisfied 2 consecutive times during finalizing (polling 1s, confirmed in about 2-3s); a hint signal that only speeds up settlement | `.networkUnavailable` (offline evidence set) | `voice.error.networkUnavailable(Saved)` |
| Delivery | Clipboard write failed (`setString` returns false) | Completes with `.internalError` | `voice.error.clipboardWriteFailed` |
| Completion | Recording duration <500ms / no deliverable text (empty or only punctuation) / has text | None | None / `voice.error.noAudioInput` (no deliverable text lands an "empty recording" record, see dictation-records.md) / outcome copy |

## 4. Invariants

- `begin` / `cancel` / `fail` all advance the generation (Q1).
- finalizing is a bounded state: the settle watchdog is armed on entry, covering pump drain, finalize send and waiting for wrap-up as a whole, and does not depend on any single await returning; sending the finalize frame is additionally hard-aborted by a 5s client budget; the dead-link probe (a hint signal) can trigger settlement early during this time, and the budget fallback is unchanged.
- Revalidate after any `await`: `isCurrent(gen)` + `session != nil` + the state allows the event.
- Every terminal state (complete / fail / cancel) emits the completion callback exactly once (success/cancel via `captureRunnerDidComplete`, failure via `captureRunnerDidCompleteFailure` with the save result passed back); a dismiss after `failed` does not emit again.
- `teardown` closes capture and the client and cancels sessionTask / audioTask / latchTimerTask / maxSessionTask / settleTask; `recoveryTask` is started by fail and cancelled by a keyDown retry or cancel; latchTimerTask / maxSessionTask are also cancelled on entering finalizing.
- The tap/hold latch is produced only by the on-screen voice key (`HardwareSourceKind.screen`); a keyUp from a macOS source ends it.
- finalize must be ordered after all audio.

## 5. A2 state feedback mapping

| Trigger point | Runner signal | Product-layer requirement |
|--------|-------------|-----------|
| S1 idle/ready | snapshot `.idle` | TBD |
| S2 start recording | snapshot `.preparing` | Required, one-shot, carrier ≤200ms TBD |
| S3 recording | snapshot `.recording` | Required, persistent |
| S4 long-press confirmed | pushToTalkMode `.hold` | TBD |
| S5 end recording | snapshot `.finalizing` | TBD |
| S6 processing | `.preparing` / `.connecting` / `.finalizing` | Required, persistent |
| S7 long audio | No dedicated signal, derived from duration | TBD |
| S8 complete | `.idle` + `userMessage` + completion | Required, one-shot |
| S9 failure | `.failed` + `userMessage` + completion | Required, one-shot |
| S10 network unavailable | `.failed` + `.networkUnavailable` | Required, one-shot |
| S11 permission missing | `.failed` + `.permissionDenied` | Required, one-shot |
| S12 connection failed | `.failed` + `.connectionFailed` | TBD |

## 6. B1.5 failure retrieval seam

- Terminal states are dequeued from the coordinator: success/cancel via `captureRunnerDidComplete(_:)`, failure via `captureRunnerDidCompleteFailure(_:)` (awaits writing the record and re-checks the save result); local dictation records (the recording bypass output and the B1.5 three-state mapping) are consumed at the coordinator layer via `DictationSessionRecorder` without intruding into the runner — see [dictation-records.md](dictation-records.md).
