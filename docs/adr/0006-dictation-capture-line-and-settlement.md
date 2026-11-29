---
doc_type: adr
status: accepted
project: slashvibe
tags:
  - voice-input
  - capture
  - timeout
---

# 0006 Dictation Capture Line and Settlement Semantics

## Background

Three symptoms that have already bitten users share one root: when the macOS source is released before the handshake completes, the microphone only stops after the caps fetch, the WS handshake and the server's connection to the ASR upstream all finish, so the stop timing is dragged along by the network; two waits in the connection phase have no explicit timeout, with the caps HTTP and the TCP connection each using the URLSession default of about 60 seconds; a connection-type failure immediately interrupts a recording in progress. The root cause is that the lifecycle of the physical capture is bound to the session state machine.

## Decision

The dictation pipeline is rearranged by four first principles. For the full contract of the target state see [Capture line and settlement semantics](../modules/VoiceInput/capture-settlement.md), which is the sole authoritative text for this design.

1. **Sovereignty over recording is in the user's hands.** Start and stop are decided only by user input, and no network or server state has the authority to stop the microphone. The only exception is the next item.
2. **Local recording is an asset.** It is persisted to disk continuously under any network state; a failure only means this one did not become text, and the audio is in hand and can be retried at any time.
3. **Recovery should be restrained.** No automatic retry; when disconnect recovery is added, it will accept only resuming the same session (resume). Resume is not implemented today; this fixes the boundary.
4. **The server has stop-loss authority.** When there is no audio during processing (audioIdle, 8 seconds) the server wraps up proactively, and the client only marks recognition interrupted without stopping the microphone; continuous no-speech for 10 seconds (noSpeech) is a fatal final outcome; the 285-second duration limit is wrapped up proactively by the client, and the server's 300-second hard kill is only a fallback. The only exceptions where the system stops recording proactively are two: the 285-second duration limit and noSpeech — the former protects the resource ceiling, and the latter presupposes that the server has proven continuous silence; sovereignty protects speaking, and there is nothing to protect in silence.

Landing form: extract a standalone capture line component (CaptureLine) that holds the capture lifecycle; failures are divided into two classes — locally determined facts (class A) prompt immediately without starting the microphone, and bad news only known after a network round trip (class B) is only marked, recording continues, and it is reported at settlement; there are only two settlement trigger points: the user stops (the 285-second duration limit wraps up through the same path), and noSpeech from the server stops the microphone immediately; receiving closed during recording only marks recognition interrupted without stopping the microphone, and when the user stops it is settled with the recognition-interrupted outcome.

## Rejected Alternatives

- **A minimal fix that only changes the state machine guard.** Fewest lines, but "stopping capture is not gated by session state" remains a convention rather than a structural guarantee, and similar mistakes will recur.
- **A short client-side timeout in the recognition phase (e.g., a 10-second total budget).** When the server timeout expires it degrades and delivers text, whereas a client timeout is a hard abort; pushing the budget to the client cuts off healthy but slow sessions, the wrong direction. The wait time of the recognition phase follows the server.
- **Automatic background retry after failure and paste the text.** The user's focus has moved away, and pasting text into an input field that may have changed is a dangerous action; retry stays manual (initiated from the records page).
- **Abandon the connection as soon as the microphone stops.** Discarding a session that is about to be established equals throwing away what the user just said; the correct semantics is to decouple stopping the microphone from keeping the connection alive, with each of the two lines running to completion.
- **Implement disconnect resume now.** The WebSocket protocol has no ability to resume the same session, and the backend would need to add protocol support; resume is not implemented.

## Related

- Authority: [[modules/VoiceInput/capture-settlement]]
- Related: [[modules/VoiceInput/voice-session-state]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Depends on: [[adr/0001-macos-app-as-business-source]]
