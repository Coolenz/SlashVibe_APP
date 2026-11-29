---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: VoiceInput
tags:
  - voice
  - speech-runtime
  - scene-routing
---

# VoiceInput Module Architecture

Turns one "press to talk" into polished text and pastes it into the input field the user currently has focused. Pipeline: hardware or hotkey trigger → capture → cloud ASR → server-side polish → paste. This document is the entry point and records only rules and design cleverness that cannot be seen from the code; for details see the in-depth documents and the code.

## Data flow

```mermaid
flowchart LR
  Trig["Trigger: hotkey or device KEY"] --> Prep["preparing: permission gate + capture first + focus capture + caps"]
  Prep --> Conn["connecting: WS handshake session.start+sceneContext"]
  Conn --> Rec["recording: audio pump nonisolated uplinks PCM"]
  Rec --> Fin["finalizing: session.finalize after draining"]
  Fin --> Srv["Server ASR + template selection by scene injected polishDone"]
  Srv --> Cmp["completion: recording shorter than 500ms or no deliverable text is discarded, otherwise paste"]
  Cmp --> Idle["idle: returns automatically after about 1.4s"]
```

Business source of truth is in the Application coordinators, not in views or Infrastructure adapters: `VoiceSessionCoordinator` holds the outward projection `VoiceSessionSnapshot`, and the internal source of truth for a single push-to-talk is held by `VoiceCaptureSessionRunner`. `SlashVibeApplication` does not depend on macOS APIs / network SDKs and depends only on Domain protocols; concrete capabilities are injected by Infrastructure and App.

## Design cleverness by stage

### Trigger and capture

- **Capture precedes the handshake**. On key down `startCapture` runs immediately, and audio during the WS handshake is buffered and queued inside the stream so the start of the sentence is not lost; the audio pump starts only after `opened`.
- **tap/hold applies only to the device**. board KEY1 ≤400ms is a tap (ends at the next key down), >400ms is a hold (ends at this key up); the macOS trigger has no latch and ends at key up. Recording always starts at key down.
- **Sample rate declaration and conversion share a source**. The `sampleRate` of `session.start` must be taken from `settings.sampleRate` together with the capture conversion target, otherwise the server interprets the bytes at the wrong rate and ASR returns nothing.

### ASR session

- **The audio pump is nonisolated**. After `opened` the global executor sends block by block directly to the client actor without main actor scheduling -- a busy main actor causes send lag and finalize jumping ahead.
- **finalize comes after all audio**. `requestEnd` = stop capture → wait for the pump to drain → only then send `session.finalize`; the semantics is "all audio has been delivered", and the server ignores late audio during wrap-up.
- **Watchdog timeouts come from caps `timeouts`**: handshake 10s, maxSession proactive wrap-up, settle 15s after finalize, automatic return to idle about 1.4s after a failure.

### State machine

- **6 states** (idle/preparing/connecting/recording/finalizing/failed), with transitions funneled into a single `transition(from:)`: external events normalized, internal receipts unified as `VoiceCaptureSessionEvent`, and side effects and snapshot commits all in one place.
- **Generation advancing prevents stale**. begin/cancel/fail all advance the generation; after any `await` you must `guard isCurrent(gen) && session != nil`.
- **Failure is a transient outcome**. Details go through `SpeechFailure` + the snapshot `userMessage` and do not enter the state enum; it returns to idle automatically after about 1.4s, can be re-pressed or canceled and restarted; each terminal state emits completion only once.

### Polish

- **Done within the server-side ASR session**. The `session.start.polish` object carries `provider/model` and produces `polishDone`; the client has no separate polish call.
- **Short dictation is routed by the server**. When the text is ≤ 12 characters and the recording < 2.5s the polish LLM is skipped and `polishDone` returns the original text as is (`status=ok` / `changed=false`); recordings shorter than 2.5s do not take part in the second-pass race (`secondPass=short_bypass`). The client consumes the same shape, with no protocol branch.
- **sceneContext drives template selection**. With scene context the server selects the template by AI/email/chat/Others and injects it (see [Scene routing](scene-routing.md)).

### Scene context

- **Judgment is independent of AX**: only `bundleId` + URL (the URL is read for 7 browsers), no AppleScript (to avoid the Automation TCC prompt); priority `ai > email > work-im > personal-chat > other`.
- **Two layers of rules in the same format**: a bundled JSON fallback + remote `GET /v1/speech/scene-rules` (ETag/304, 24h in-memory TTL).
- **AI scene: AX main context + OCR supplement** -- structured AX body/history clue lines first, frozen-window OCR lines after, combined into one `screenLines` array. See [Scene routing](scene-routing.md) for details.
- Capture is all best-effort and does not block the session; `useAXApplicationContext` and `useScreenOCRContext` gate the two capture chains separately, either can degrade to the other on failure, and when neither has a result only the base scene is uploaded.

### Delivery

- **A single publish writes the target field at most once**. Write the clipboard first, then deliver Cmd+V once; without Accessibility trust or when pasting fails fall back to the clipboard, without pretending it has been pasted. Falling through to paste after AX `SetAttributeValue` is forbidden -- the same text must not appear in two places.
- **Very short or empty audio is discarded**. A whole recording <500ms is discarded, an empty `final.text` is discarded, and empty content is not delivered.

### Dictation records

- Recording bypass artifact: local dictation records are consumed in the coordinator layer through `DictationSessionRecorder`, without intruding on the runner (see [Dictation records](dictation-records.md)).

## Where to read details

| Topic | Document |
|------|------|
| State machine matrix, transitions, exception mapping | [voice-session-state](voice-session-state.md) |
| Mac runtime, audio capture and sampling | [speech-runtime](speech-runtime.md) |
| ASR/polish WebSocket timing, events and fields | [speech-websocket-protocol](speech-websocket-protocol.md) |
| Speech recognition adapter (the user's own recognition service, connected through a streaming JSON Lines protocol; an optional alternative alongside SlashVibe Cloud, no sign-in needed) | Protocol [speech-adapter-protocol-v1](speech-adapter-protocol-v1.md); App-side implementation [custom-speech](custom-speech.md); integration guide [custom-speech-guide](custom-speech-guide.md); examples `Examples/speech-adapters/` |
| Scene routing, AI context selection algorithm, privacy egress | [scene-routing](scene-routing.md) |
| Dictation record storage | [dictation-records](dictation-records.md) |
| Layering and module boundaries (global methodology) | [layer-guidance](../../architecture/layer-guidance.md) |
| Source of truth | `Sources/SlashVibe{Domain,Application,Infrastructure}/Voice/` |

## Related

- Depends on: [[modules/VoiceInput/speech-runtime]]
- Related: [[modules/VoiceInput/speech-websocket-protocol]]
- Related: [[modules/VoiceInput/voice-session-state]]
- Related: [[modules/VoiceInput/scene-routing]]
- Related: [[modules/VoiceInput/dictation-records]]
- Related: [[architecture/layer-guidance]]
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceSessionCoordinator.swift`
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceCaptureSessionRunner.swift`
- Implemented by: `Sources/SlashVibeDomain/Voice/SceneRouting/`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/Audio/SystemMicCaptureSource.swift`
