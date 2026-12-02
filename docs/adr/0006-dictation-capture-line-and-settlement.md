# 0006 Dictation Capture Line and Settlement Semantics

Decouple physical microphone capture (`DictationCaptureLine`) from the network recognition session so user input—not network state—controls recording, and every recording is persisted locally for manual retry.

## Context

Binding physical microphone capture to the network session state machine caused three user-facing failures:

- Releasing the push-to-talk trigger before handshake completion left the microphone open until the capabilities fetch, WebSocket handshake, and upstream ASR connection all finished.
- Capabilities HTTP and TCP connect waits had no explicit timeout beyond `URLSession`'s ~60-second default.
- Connection-layer errors immediately aborted an in-progress recording.

## Decision

Separate physical capture from network recognition around four principles (full contract in [Capture line and settlement semantics](../modules/VoiceInput/capture-settlement.md)):

1. **The user owns recording.** Only user input starts or stops the microphone; network and server state cannot stop it, except for the two stop-loss cases below.
2. **Local audio is a durable asset.** Audio is written to disk continuously regardless of network state so failed sessions can always be retried manually from dictation records.
3. **Recovery is restrained.** No automatic retry or background paste. Future disconnect recovery may only resume the same session (not yet implemented).
4. **Stop-loss is bounded.** Only two system conditions stop recording proactively: the client duration limit (`maxSession − finalizeSettle`, derived from server capabilities) and a server-confirmed continuous silence (`noSpeech`). Transient server idle (`audioIdle`) or a mid-recording disconnect only marks recognition as interrupted without stopping the microphone.

Implementation shape: `DictationCaptureLine` owns the physical capture lifecycle. Locally known failures (class A) surface immediately before starting the microphone; network-discovered failures (class B) are recorded silently while capture continues and reported at settlement. Settlement runs only when the user stops (or hits the client duration limit) or when the server signals `noSpeech`.

## Consequences

- **Positive**: Releasing the trigger stops the microphone immediately regardless of handshake or network latency.
- **Positive**: Every recording survives network failures on disk for manual retry.
- **Negative**: Class B network failures remain silent during recording and surface only at settlement.
- **Negative**: Failed sessions require manual retry from dictation records rather than automatic retry or session resume.

## Alternatives Considered

- **Patch only the state-machine guard**: Rejected. Leaves capture decoupling as a convention rather than a structural invariant.
- **Add a short client-side recognition timeout (e.g., 10 seconds)**: Rejected. A client abort cuts off slow but healthy sessions that the server would otherwise degrade and deliver.
- **Retry automatically in the background and paste the result**: Rejected. Focus may have moved to another input field, making delayed paste unsafe.
- **Abort the connection as soon as the microphone stops**: Rejected. Discards speech that was already captured while the session was establishing.
- **Implement disconnect resume now**: Rejected. The WebSocket protocol does not support resuming a session yet.

## Related

- Authority: [[modules/VoiceInput/capture-settlement]]
- Related: [[modules/VoiceInput/voice-session-state]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Depends on: [[adr/0001-macos-app-as-business-source]]
