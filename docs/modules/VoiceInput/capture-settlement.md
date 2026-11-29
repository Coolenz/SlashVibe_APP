---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: VoiceInput
tags:
  - speech-runtime
  - capture
  - timeout
---

# Capture Line and Settlement Semantics

The contract of the dictation capture line and its settlement. For the decision background and rejected alternatives, see [ADR 0006](../../adr/0006-dictation-capture-line-and-settlement.md).

## First Principles

1. **The user owns recording.** Start and stop are decided only by user input; no network or server state has the authority to stop the microphone. For exceptions see item 4.
2. **Local recording is an asset.** It is written to disk continuously under any network condition; a failure only means this attempt was not converted into text, and the audio is kept and can be retried.
3. **Keep recovery restrained.** No automatic retry; when disconnect recovery is added, it will accept only resuming the same session (resume). Resume is not implemented today; this fixes the boundary.
4. **The server has stop-loss authority.** The server cuts losses on no audio frames for 8 seconds (audioIdle, auto-finalize and end with closed), no speech for 10 seconds (noSpeech, fatal terminal), and an over-long session (300s hard kill); the 285s duration cap is a client-initiated finalize. Stop-loss is the server's resource management, and how the client responds is decided by the settlement rules; the two dimensions are orthogonal: audioIdle and the other fatals during recording only mark and do not stop the mic; noSpeech stops the mic immediately and settles. There are exactly two exceptions where the system stops recording on its own — the 285s duration cap and noSpeech: the former protects the resource ceiling, and the latter presupposes that the server has proven there was no speech for 10 seconds, so sovereignty protects speaking and there is nothing to protect in silence.

## Settlement Rules

The two dimensions are orthogonal: **server stop-loss** is the server's resource management — when to finalize and when to kill the session; **client settlement** decides how to respond — whether to stop the mic, when to settle, and which outcome to settle into, all decided by client rules. Server stop-loss never directly confiscates the microphone; to the client it is only an input signal.

Settlement means one recording reaching a terminal state: deliver text, recognition interrupted (kept for retry), or failure (recording kept locally, retryable on the records page). There are two delivery destinations: the focused input field (paste or copy, counted in usage and local records) and the Screen's Other row (fill back the original text, no polish requested, no history or usage written). There are only two kinds of settlement triggers:

1. **User stop (including the duration cap finalizing on the same path)**: keyUp / overlay ✓ / board press again from the same source / tap press again; the duration cap uses the same path — the client finalizes proactively at maxSession − finalizeSettle (= 300 − 15 = 285s, same source as caps), taking the same path as a user stop, and the server's 300s hard kill (WS_SESSION_TOO_LONG, an upstream Soniox load constraint) is only the fallback.
2. **The server proves there is no speech in progress**: `WS_NO_SPEECH`, stop the mic and settle immediately (see the end of this section).

**Two-state role of closed**: during finalizing = completion signal, deliver immediately (recording has stopped, the text is complete; closed is the only completion boundary). During recording = **only marks "recognition incomplete", does not trigger settlement, does not stop the mic** — speech in progress is not interrupted and stays quiet; when the user stops, it settles with the "**recognition interrupted**" outcome: no text is pasted, the accumulated first-half text and the full recording (including what was said after closed) are saved together into the dictation record, with the prompt "Recognition interrupted, recording saved, you can retry recognition on the records page". Silently pasting half a text would be taken as a complete result, which is a correctness trap, so recognition interrupted does not paste. Receiving closed during recording only comes from uplink stall (audioIdle auto-finalize; while the mic is running audio frames do not stop, so it is almost always a transport stall) or the first-pass engine's upstream stream drop, and is rare on a healthy network.

Connection-type bad news **does not trigger settlement**: only mark, recording continues and stays quiet (no prompt), waiting for one of the two triggers above. Settlement copy carries "recording saved, can retry" (except empty capture — it has nothing to keep).

If at settlement it was never connected or the session is already dead: skip finalizing and settle directly with the marked outcome (failure, or recognition interrupted).

When a fatal error arrives during finalizing, fail-settle immediately without waiting for the settle watchdog: deferred settlement protects a recording still in progress, and after the user stops there is nothing to protect, so no pointless waiting. Typical scenario: uplink breaks after the 285-second proactive finalize, and the server's 300-second hard kill issues `WS_SESSION_TOO_LONG`.

`WS_NO_SPEECH` (audio keeps arriving but no voice evidence for 10 seconds) arriving during recording stops the mic and settles immediately ("No speech detected"): the server has proven there is no speech in progress, and there is nothing to protect. Unified principle: **deferred settlement protects speech in progress; settle only when the user stops, when the 285s duration cap triggers a proactive finalize (same path as a user stop), or when the server can prove there is no speech (noSpeech).**

## Failure Classification

**Class A — locally determined facts, decidable at keyDown, prompt immediately, do not start the mic:**

- No network interface (NWPathMonitor reports unsatisfied).
- Microphone permission denied (already the case today: the permission gate comes before capture).
- Not logged in (SlashVibe Cloud selected and no local credential; `SpeechFailure.loginRequired` → `voice.error.signInOrConnectSpeech` "Sign in or connect a speech service required", shown for 2.8s). A speech recognition plugin needs no account, so this pre-check is not done for it.
- Capture device unavailable / failed to start (found within milliseconds, the recording itself does not exist, behavior same as class A).

**Class B — bad news only known after a network round trip, only mark, keep recording, stay quiet:**

- caps failure or timeout (3s, usually a cache hit).
- Transport-layer connect timeout (2.5s, no retry at the deadline).
- Waiting-for-opened timeout (10s, includes the time for the server to connect to the ASR upstream; compressing it would wrongly kill a healthy slow path).
- Disconnect mid-transmission.
- Server fatal error (except `WS_NO_SPEECH` — it stops the mic and settles immediately, see "Settlement Rules").
- Authentication failure (credential present but rejected by the server, rare; no local credential belongs to class A) — keep the `.server` attribution.

## Timeout Budgets

| Stage | Budget | Owner | Behavior at deadline |
|------|------|------|----------|
| caps HTTP (on cache miss) | 3s | Client | Class B marking |
| Transport-layer connect | 2.5s | Client | Class B marking, no retry |
| Wait for opened | caps `handshake` (issued by the server, currently 5s) | Aligned with server | Class B marking |
| finalize frame send | 5s | Client | Connection-failure settlement (WS send is not bound by the URLSession timeout; a hard abort is set on our own) |
| settle watchdog | finalizeSettle 8s + polish 12s + margin; armed on entering finalizing, covering drain + send + wait | Aligned with the sum of the two server parameters | Failure settlement, attributed by whether the finalize frame was delivered (not delivered = connection failure, delivered = recognition timeout) |
| Dead-link probe | Poll NWPath during finalizing (1s × 2 consecutive confirmations, about 2-3s) | Client | Settle early as network unavailable. Hint signal: NWPath only sees the local egress path and cannot see an upstream black hole, and no probing during the recording phase (keeps class B silent); each budget still acts as the fallback |
| Duration cap | 285s proactive finalize, with the server's 300s hard kill as fallback | Same source as caps | Same path as user stop (proactive finalize) |

Backend-verified defaults for short dictation: handshake 5s · firstAudio 10s · audioIdle 8s · noSpeech 10s · finalizeSettle 8s · polish 12s · maxSession 300s.

Rationale for the split: **a server timeout expiring is a degraded delivery** (finalize expiry delivers the text so far, polish expiry delivers the original text), while **a client timeout is a hard abort**. So the connect phase (decided by the client) is tight, and the recognition phase (decided by the server) is aligned to the server parameters. The settle watchdog is the sum of the two parameters. On the healthy path the recognition tail is 1-3s, and the 25s budget is used up only on pathological paths.

## Capture Line Component

Independent lifecycle: stopped → starting → running → ended.

- **keyDown starts**: permission gate → route preparation → start the mic (with one retry), and local recording starts writing to disk at the same time.
- **keyUp goes straight to stop**: does not wait for the caps fetch or the WS handshake; audio already recorded stays in the buffer and is drained and sent by the audio pump once the connection is ready.
- **Released before start finished**: stop as soon as start completes, closing off the stuck state of "stop came before start and the microphone cannot be turned off".
- **Device cue sound**: when capture is actually open on the Screen's microphone, the capture line reports start via `DictationRecordingCuePort`; after capture stops it reports stop, so the stop cue sounds before the recognition result. Rounds that fell back to another microphone and rounds cancelled before start completed report nothing. Delivery is done by the host's recording-state relay, does not block capture, and failures are not passed back to the capture line; the relay notifies the device with the address-1 `0x2A` recording state (`USBRecordingState`).
- **When the session dies**: keep recording and keep writing to disk.

Minimal interface exposed to the session side (runner): start result (success / permission denied / failure), audio stream (still drainable after stop), whether already stopped, captured byte count (for empty-recording attribution), recording file finalize and discard. The session state machine only consumes these; capture events add no new state machine events (the start result maps into existing transitions).

Source-of-truth split: capture truth lives in the capture line, session truth lives in the runner's snapshot; timeout values on the server side are as issued by caps, and client-side (connect budget) values are client constants.

## Retained Exceptions

- **Tutorial**: when a stop intent is received before the handshake completes, the delayed mic-stop path is kept — an immediate stop risks losing the last 1-2 seconds of onboarding recording. TODO: remove this exception after real-device verification.
- **resume**: disconnect recovery only accepts resuming the same session (no re-feeding audio, no wasted compute), which requires a new protocol capability from the backend; not implemented, only this boundary is kept.

## Related

- Depends on: [[adr/0006-dictation-capture-line-and-settlement]]
- Related: [[modules/VoiceInput/voice-session-state]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Related: [[modules/VoiceInput/speech-websocket-protocol]]
- Related: [[modules/VoiceInput/dictation-records]]
- Implemented by: `Sources/SlashVibeApplication/Voice/DictationCaptureLine.swift`, `VoiceCaptureSessionRunner.swift`, `Sources/SlashVibeDomain/Voice/NetworkInterfaceStatusSource.swift`, `Sources/SlashVibeInfrastructure/Voice/NetworkPathMonitorStatusSource.swift`, `DictationRecord.interrupted`
