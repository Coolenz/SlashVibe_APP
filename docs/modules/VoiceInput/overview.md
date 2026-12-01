# VoiceInput

Voice input turns one press-to-talk into polished text and writes it into the input field the user has focused. The pipeline is: trigger (Screen KEY1 or a Mac trigger) → capture → recognize → polish → deliver. This page is the entry point of the module. It records only the rules and trade-offs that the code does not show; the details are in the document map.

## Responsibilities

```mermaid
flowchart LR
  Trig["Trigger: Screen KEY1 or a Mac trigger"] --> Prep["preparing: permission, capture, focus target, caps"]
  Prep --> Conn["connecting: session.start handshake"]
  Conn --> Rec["recording: audio pump uploads PCM"]
  Rec --> Fin["finalizing: drain audio, then send session.finalize"]
  Fin --> Srv["Server recognizes and polishes with the scene's template"]
  Srv --> Cmp["Completion: deliver or discard"]
  Cmp --> Idle["idle: returns at once"]
  Prep & Conn & Rec & Fin --> Fail["failed: an error in any stage"]
  Fail -->|"after 1.4s; 2.8s for failures that need the user"| Idle
```

`VoiceSessionCoordinator` publishes the outward snapshot `VoiceSessionSnapshot`; the internal state of one press-to-talk is held by `VoiceCaptureSessionRunner`. The rules for where business state lives and for layer dependencies are in [State and data flow](../../architecture/state-and-data-flow.md) and [Layer guidance](../../architecture/layer-guidance.md).

The module splits at the `SpeechSessionClient` / `SpeechSessionStarter` / `SpeechCapabilitiesSource` seam. Everything above it is independent of the recognition engine; the documents in the last layer of the map describe what sits below.

Two recognition engines share this state machine: SlashVibe Cloud (WebSocket, sign-in required, with server-side polish and scene context) and a speech recognition plugin (local process, recognition only, no sign-in).

Delivery has two destinations. By default the text is pasted into the focused input field. When the user speaks on the "Other" row of a Screen question card, the original text is returned to the Screen instead: no paste, no polish request, no dictation record and no usage count.

### Document map

Read top to bottom: the session layer states the rules first and the mechanism second.

| Layer | Topic | Document |
| --- | --- | --- |
| Session | Rules: who stops the microphone, when a recording settles, failure classes, time budgets, capture line | [capture-settlement](capture-settlement.md) |
| Session | Mechanism: the event-by-state matrix, failure-to-copy mapping, invariants | [voice-session-state](voice-session-state.md) |
| Capture and delivery | Which microphone is used, the capture and conversion chain | [audio-capture](audio-capture.md) |
| Capture and delivery | Single-write delivery into the target app | [text-delivery](text-delivery.md) |
| Context | Scene classification, screen lines, privacy boundary | [scene-routing](scene-routing.md) |
| Records and dictionary | Dictation record storage, states and manual retry | [dictation-records](dictation-records.md) |
| Records and dictionary | Source app and scene of a record | [dictation-source-context](dictation-source-context.md) |
| Records and dictionary | Dictionary and auto-learning | [dictionary](dictionary.md), [dictionary-auto-learn](dictionary-auto-learn.md) |
| Recognition engine | Cloud WebSocket frames, fields and timing | [speech-websocket-protocol](speech-websocket-protocol.md) |
| Recognition engine | Plugin protocol, App-side implementation, integration guide | [speech-adapter-protocol-v1](../Plugins/speech-adapter-protocol-v1.md), [custom-speech](custom-speech.md), [custom-speech-guide](custom-speech-guide.md) |

## Core Contract

### Trigger and capture

- **Capture precedes the handshake.** Capture starts at once when the key goes down (`DictationCaptureLine.begin`). Audio captured during the handshake stays in the capture stream and is consumed by the audio pump only after `opened`, so the start of the sentence is kept.
- **Tap and hold belong to Screen KEY1 only.** A release within 400 ms is a tap: recording ends at the next key down. Holding past 400 ms is a hold: recording ends at release. A Mac trigger has no such latch and ends at release. Both start recording at key down.
- **The capture conversion rate and `session.start.sampleRate` come from one setting.** When they differ, the server reads the bytes at the wrong rate and recognition returns nothing. The request builder clamps the declared value to `caps.sampleRates`: when the setting is outside `caps.sampleRates`, the declaration takes the first caps entry while capture still converts at the setting's rate.

### Session

- **The audio pump runs off the main actor.** After `opened`, `pumpAudio` (`nonisolated`) sends each block to the session client directly. Scheduled through the main actor, audio would lag whenever it is busy and `session.finalize` would arrive ahead of the audio.
- **`session.finalize` is sent after all audio.** Ending a recording runs in this order: stop capture → wait for the audio pump to drain → send `session.finalize`. The server ignores audio that arrives during wrap-up.
- **The three timeouts aligned with server windows derive from caps `timeouts`.** The handshake wait uses `timeouts.handshake`; the proactive wrap-up happens at `maxSession − finalizeSettle`; the settle watchdog starts on entering `finalizing` with a budget of `finalizeSettle + polish + 5s`. Values and sources are in [capture-settlement](capture-settlement.md#timeout-budget).

### State machine

- **Six states, one transition entry.** The states are idle, preparing, connecting, recording, finalizing and failed. External inputs (keys, overlay buttons) and internal receipts (permission, handshake, server events, timeouts) are normalized into `VoiceCaptureSessionEvent`, and `transition(from:)` does the state check, side effects, snapshot commit and generation advance in one place.
- **Generation keeps stale events out.** begin, cancel and fail each advance the generation. After every `await`, check `isCurrent(gen) && session != nil`.
- **failed is a transient state.** Failure details live in `SpeechFailure` and the snapshot's `userMessage`, outside the state enum. failed returns to idle after 1.4 s; failures that need the user (not signed in, no speech detected, empty capture) stay 2.8 s. During that time another key press or a cancel starts over. Each terminal state emits completion once.

### Polish and scene context

- **Polish runs inside the recognition session.** `session.start.polish` carries `provider`, `model` and `styleLevel`, and the result comes back as `polishDone`. The client makes no separate polish call.
- **Scene context is uploaded only when three conditions hold.** Polish is requested, the user's scene-awareness switch is on, and the server delivers scene templates (`caps.polishScenes` is not empty). With any one missing, nothing is uploaded and the server uses the generic template.
- **Scene classification uses only `bundleId` and URL.** The URL is read only for the browsers listed in the rules (7 in the bundled rules), by walking AX nodes; AppleScript is not used, so the Automation permission prompt never appears. Match priority is ai > email > work-im > personal-chat > other.
- **Screen lines have two sources and two destinations.** AX lines and OCR lines of the frozen window are merged into one `screenLines` array (AX first, de-duplicated OCR after), used only for scene context. `context.asr` is sent separately: AX lines first, and OCR lines produced within 2.5 s only when AX is empty. Each is sent at most once.
- **Context capture is best-effort.** `useAXApplicationContext` and `useScreenOCRContext` gate the two capture chains; when one fails, the other is used alone. AX context and OCR capture run alongside the handshake and do not block the session; results that arrive late are re-sent through `context.polish`. Details are in [Scene routing](scene-routing.md).

### Delivery

- **One publish writes the target field at most once.** Write the clipboard first, then send Cmd+V once. Without Accessibility trust, or when Cmd+V is not posted, the text stays on the clipboard and the outcome reports "copied". Writing the field through AX `SetAttributeValue` after Cmd+V is forbidden: the same text would appear twice.
- **Recordings that are too short or have no deliverable content are discarded.** Nothing is delivered when the recording is under 500 ms, or when `final.text` contains no letter or digit (for example only `♪`). An empty recording is still saved as a dictation record with a prompt to check the microphone; the rules are in [capture-settlement](capture-settlement.md#settlement-rules).

### Dictation records

- **The coordinator layer decides what is stored.** At the terminal state the runner hands the full `VoiceSessionCompletion` to the coordinator, and `DictationHistoryCoordinator` decides whether to save it. On the failure path the runner waits for the "recording saved" verdict and uses it to choose the prompt. See [Dictation records](dictation-records.md).

## Related

- Depends on: [[adr/0006-dictation-capture-line-and-settlement]]
- Related: [[architecture/layer-guidance]]
- Related: [[modules/Device/links/controller-input-interface]]
- Related: [[pitfalls/mac-audio-capture]]
- Implemented by: `Sources/SlashVibeApplication/Voice/`, `Sources/SlashVibeDomain/Host/Voice/`, `Sources/SlashVibeInfrastructure/Voice/` (including `SpeechPlugin/`); the dictionary lives in the matching `Dictionary/` folders
- Tests: `Tests/SlashVibeLogicTests/App/Voice/`
