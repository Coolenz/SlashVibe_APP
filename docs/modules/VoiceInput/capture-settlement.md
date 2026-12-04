# Capture Line and Settlement Semantics

This page is the contract of the dictation capture line and its settlement: who starts and stops the microphone, how failures are classified, and what the time budget of each stage is. For the decision background and the rejected alternatives see [ADR 0006](../../adr/0006-dictation-capture-line-and-settlement.md).

## First Principles

1. **The user owns recording.** Only user input starts and stops recording; network and server state have no authority to stop the microphone. There are exactly two exceptions, in item 4.
2. **The local recording is an asset.** Under any network condition the recording is written to disk continuously. A failure only means this attempt was not converted into text; the recording is kept and can be retried from the records page.
3. **Recovery stays restrained.** There is no automatic retry.
4. **The server stops losses; the client settles.** The server wraps up after a period without audio frames, terminates on sustained silence, and hard-kills an over-long session. Whether the microphone stops, when settlement happens and which outcome it produces are decided by client rules. The system stops recording on its own in exactly two cases: the client duration cap (`maxSession − finalizeSettle`, on the same path as a user stop), and `WS_NO_SPEECH`, where the server has proven sustained silence.

## Settlement rules

Settlement means one recording reaches a terminal state with a result: deliver text, recognition interrupted (kept for retry), or failure (recording kept locally, retryable from the records page). Cancel, discard-too-short, discard-empty and fill-back to the Screen are also terminal states; their rules are in [voice-session-state](voice-session-state.md). Delivery has two destinations: the focused input field (paste or copy, counted in usage and local records), and the Screen's "Other" row (the original text is returned; no polish is requested; no record and no usage are written).

There are exactly two settlement triggers:

1. **The user stops.** keyUp, the overlay's ✓, and Screen KEY1 pressed again during a recording all count. The duration cap takes the same path: the client wraps up proactively at `maxSession − finalizeSettle`, and the server's `maxSession` hard kill is only the fallback.
2. **The server proves nobody is speaking.** When `WS_NO_SPEECH` arrives, the microphone stops and settlement runs at once.

The principle throughout: **deferred settlement protects speech in progress**, so settlement happens only in these two cases.

**The two roles of `closed`.** During finalizing, `closed` is the completion signal and the text is delivered at once; it is the only completion boundary. During recording, `closed` only records the "recognition interrupted" mark: no settlement, no microphone stop, no prompt. When the user stops, the recording settles as recognition interrupted: nothing is pasted, and the accumulated partial text and the full recording (including whatever was said after `closed`) are stored together in the dictation record. The overlay prompt is `voice.error.recordingSaved`, or `voice.error.internal` when the recording was not saved; the records page shows "Recognition interrupted". Silently pasting half a sentence would pass as a complete result, so recognition interrupted does not paste.

**Connection-type bad news does not trigger settlement.** It is only marked; recording continues without a prompt until one of the two triggers above. Settlement copy carries "Recording saved", except for an empty capture, which has nothing to keep.

**When the session never connected or is already dead at settlement:** skip the wrap-up and settle directly by the mark, as failure or as recognition interrupted.

**A fatal error during finalizing:** fail-settle at once without waiting for the settle watchdog. Deferred settlement protects speech in progress; once the user has stopped there is nothing to protect.

## Failure classification

**Class A: facts known locally, decided at key down, prompted at once.** In the order `begin()` checks them:

- SlashVibe Cloud selected without local credentials → `.loginRequired`, prompt `voice.error.signInOrConnectSpeech`, 2.8 s dwell. A speech recognition plugin needs no account, so this check is skipped for it.
- No network interface (NWPathMonitor reports unsatisfied; not-ready passes) → `.networkUnavailable`, and local offline evidence is recorded.
- Microphone permission denied → `.permissionDenied`. The permission gate precedes capture.
- Capture start failed (still failing after one retry), the capture stream is missing, or the audio pump ends by itself after start → `.internalError`; the audio pump case is attributed to a device disconnect.

The first three are decided before the microphone starts, so the microphone does not start. The fourth cannot be foreseen at key down and gets the same handling: settle at once.

**Class B: bad news known only after a network round trip. Only marked; recording continues without a prompt.**

- caps fetch failed or timed out (3 s; a press within 15 minutes hits the cache).
- Transport connect timeout (2.5 s, no retry at the deadline).
- Waiting for `opened` timed out (caps `handshake`). The budget includes the time for the server to connect to the ASR upstream; compressing it would wrongly kill a healthy slow path.
- Disconnected mid-transmission.
- Fatal server error, except `WS_NO_SPEECH`. It stops the microphone and settles at once.
- Authentication failure (credentials present but rejected by the server); the `.server` attribution is kept.

## Timeout budget

| Stage | Budget | Source | Behavior at deadline |
|---|---|---|---|
| caps HTTP (cache miss) | 3 s | Client constant | Class B marking |
| Transport connect | 2.5 s | Client constant | Class B marking, no retry |
| Wait for `opened` | caps `handshake` | caps (currently 5 s for cloud; the `ready` timeout of a speech recognition plugin is 10 s) | Class B marking |
| Send finalize frame | 5 s | Client constant | Connection-failure settlement. A WS send is not bound by the URLSession timeout, so the client sets its own budget |
| Settle watchdog | `finalizeSettle + polish` plus a 5 s margin; armed on entering finalizing; covers drain, send and wait | The two caps values plus a client margin | Failure settlement, attributed by whether the finalize frame was delivered: not delivered is connection failure, delivered is recognition timeout |
| Dead-link probe | NWPath polled every second during finalizing; two consecutive unsatisfied results (about 2–3 s) | Client constant | Settle early as network unavailable. Only a speed-up signal: NWPath sees the local egress path and cannot see an upstream black hole; nothing is probed during recording; each budget remains the fallback |
| Duration cap | `maxSession − finalizeSettle` | caps | Same path as a user stop, i.e. a proactive wrap-up; the server's `maxSession` hard kill is the fallback |

Server defaults delivered by caps: handshake 5 s, firstAudio 10 s, audioIdle 8 s, noSpeech 10 s, finalizeSettle 8 s, polish 12 s, maxSession 300 s. These values follow the engine's configuration; the client only reads them. finalizeSettle 8 s and polish 12 s are also the fallback the settle watchdog uses while caps are not loaded yet.

Why the budgets are split this way: **a server timeout is a degraded delivery** (a finalize expiry delivers the text so far, a polish expiry delivers the original text), while **a client timeout is a hard abort**. So the connect phase is decided by the client, with tight budgets; the recognition phase is decided by the server, aligned to its parameters.

## Capture Line Component

`DictationCaptureLine` is independent of the session state machine and is started and stopped by user input only.

- **keyDown starts it:** route preparation → permission gate → capture start (one retry on failure, redoing route preparation before it) → the recording side-channel starts writing to disk.
- **keyUp stops it at once:** it does not wait for the caps fetch or the handshake. Audio already captured stays in the buffer and is drained and sent by the audio pump once the connection is ready.
- **Released before start completed:** stop as soon as the start completes, closing off "stop came before start and the microphone cannot be turned off".
- **When the session dies:** keep recording and keep writing to disk.
- **Device cue sound:** when capture is actually open on the Screen's microphone, the capture line reports start through `DictationRecordingCuePort`; after capture stops it reports stop, so the device plays the stop cue before showing the recognition result. Rounds that fell back to another microphone and rounds cancelled before start completed report nothing. Delivery is done by the host's recording-state relay, does not block capture, and failures are not passed back to the capture line; the relay notifies the device with the address-1 `0x2A` recording state (`USBRecordingState`).

The interface exposed to the runner is only this: the start result (started, permission denied, start failed, superseded by a newer session), the capture stream (still drainable after stop), whether it has already stopped, the captured byte count (for empty-capture attribution), and the recording file's finalize and discard. The state machine consumes only these; capture events add no state machine events, and the start result maps onto existing transitions.

Where the facts live: capture facts live in the capture line, session facts in the runner's snapshot. Server timeout values are whatever caps delivers; the connect budget, the finalize send budget and the margin are client constants.

## Retained exceptions

The tutorial keeps the delayed mic-stop path when a stop arrives before the handshake completes: stopping at once dropped almost every 1–2 second take of the onboarding recording.

## Related

- Depends on: [[adr/0006-dictation-capture-line-and-settlement]]
- Related: [[modules/VoiceInput/voice-session-state]]
- Related: [[modules/VoiceInput/audio-capture]]
- Related: [[modules/VoiceInput/speech-websocket-protocol]]
- Related: [[modules/VoiceInput/dictation-records]]
- Implemented by: `Sources/SlashVibeApplication/Voice/DictationCaptureLine.swift`, `VoiceCaptureSessionRunner.swift`, `Sources/SlashVibeDomain/Host/Voice/NetworkInterfaceStatusSource.swift`, `Sources/SlashVibeInfrastructure/Voice/NetworkPathMonitorStatusSource.swift`, `DictationRecord.interrupted`
