---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: VoiceInput
tags:
  - voice
  - websocket
  - asr
  - polish
---

# ASR and polish WebSocket protocol

This is the **only** document in the Mac knowledge base that enumerates the voice WebSocket sequence, messages, and fields item by item. `speech-runtime.md` covers only Mac-side orchestration, and `scene-routing.md` covers only the production and consumption of scene context; neither maintains its own copy of the wire summary any more.

The online endpoint is `/v1/speech/ws`. The native client carries the Bearer token in the `Authorization` header of the WebSocket handshake; the first text frame after connecting must be `session.start`. Before a session the client first reads `/v1/speech/capabilities` and uses the capabilities broadcast by the server to resolve ASR, polish, term-extraction selection, and timeouts.

WebSocket control frames are not business events in the text below: the server sends a ping every 30 seconds and the client replies with a pong per the protocol; if no pong is received within 60 seconds, the server drops the half-open connection.

The code is the source of truth over this document:

- Mac encoding and decoding: `CloudSpeechSessionStarter.swift`, `CloudSpeechSessionClient.swift`.
- Mac domain mirror: `SpeechSessionClient.swift`, `SpeechEvent.swift`, `ServerContextTrace.swift`.
- Server protocol and state machine: sibling repository `slashvibe_server/apps/speech-api/internal/ws/protocol.go`, `session.go`, `errors.go`.
- Server implementation notes: `slashvibe_server/apps/speech-api/internal/ws/AGENTS.md`.

## Full sequence

```mermaid
sequenceDiagram
  participant Mac as Mac app
  participant WS as speech-api WS
  participant ASR as ASR provider
  participant EXT as term extractor
  participant LLM as polish provider

  Mac->>WS: establish connection (Bearer)
  Mac->>WS: session.start
  WS->>ASR: Start(model/language/sampleRate/hotWords)
  WS-->>Mac: opened(sessionId)

  opt screen lines resolved (recognition enhancement: AX first / OCR fallback, independent of the polish chain)
    Mac->>WS: context.asr(lines)
    WS->>EXT: start term extraction (once per session, parallel with ASR)
    Note over WS,ASR: term extraction succeeds and is non-empty → e2 connects (vocabulary = hot words ∪ terms, replay all backlog)
    Note over WS,ASR: e2 decode frontier catches up with e1 → evidence-based kill of e1 (saves half the audio cost)
  end

  loop recording
    Mac->>WS: binary PCM
    ASR-->>WS: speech activity / final text
    WS-->>Mac: speechStarted (optional, at most once)
    WS-->>Mac: final(text) (0..N)
  end

  opt scene lines later than session.start, earlier than polishing
    Mac->>WS: context.polish(sceneContext)
    Note over WS: replace the polish scene snapshot (does not trigger term extraction)
  end

  Mac->>WS: session.finalize
  opt context.polish is ready only at finalizing (an either/or with the top-up path above)
    Mac->>WS: context.polish(sceneContext)
    Note over WS: replace the polish scene snapshot (does not trigger term extraction)
  end
  ASR-->>WS: remaining final + ended
  WS-->>Mac: final(text) (0..N)
  WS-->>Mac: utteranceEnded

  opt session.start contains polish
    WS->>WS: freeze the latest sceneContext / term extraction result
    WS->>LLM: non-streaming polish
    WS-->>Mac: polishDone
  end

  WS-->>Mac: closed
  Mac->>WS: close WebSocket
```

Ordering constraints:

1. `opened` is sent only after `session.start` passes validation and the ASR upstream is connected; a start failure goes straight to a fatal `error`, with no `opened`.
2. `final` may appear during recording or after finalize, and the server sends them in arrival order; the current client joins all `final.text` of the session with spaces as the ASR original text.
3. `utteranceEnded` means ASR has delivered all `final`, but polish may not yet be done; it is not the client's completion boundary.
4. `closed` is the only boundary of normal completion. The client must keep consuming until `closed`, then publish the text and actively close the connection.
5. With polish enabled, `polishDone` is sent exactly once; without it, not sent. A polish failure also sends no WS `error`; instead `polishDone.status=failed` is followed by a normal `closed`. For short dictation (text ≤ 12 characters, recording < 2.5s) the server skips the polish LLM and the `polishDone` shape is unchanged (`status=ok` / `changed=false` / `polished` is the original text), so the client needs no branch.
6. After a fatal `error` the server closes the connection directly and sends no `utteranceEnded`, `polishDone`, or `closed`.

## Client upstream

Upstream has only four kinds of JSON text frames and one kind of binary frame.

### `session.start`

```json
{
  "type": "session.start",
  "model": "stt-rt-v5",
  "language": "zh",
  "sampleRate": 16000,
  "hotWords": ["SlashVibe"],
  "asrContextPlanned": true,
  "polish": {
    "provider": "gemini",
    "model": "gemini-3.5-flash-lite",
    "sceneContext": {
      "scene": "ai",
      "appName": "ChatGPT",
      "styleLevel": "structured",
      "screenLines": ["Line 1", "Line 2"]
    }
  }
}
```

| Field | Required | Purpose and constraints |
|---|---|---|
| `type` | Required | Fixed as `session.start`; if it is not the first message after connecting, `WS_ORDER` is triggered. |
| `model` | Required | ASR model ID; it must appear in some `asrProviders[].models` of capabilities. |
| `language` | Optional | Recognition language; omitted or empty means auto-detect, and a non-empty value must be supported by the selected ASR provider. |
| `sampleRate` | Required | PCM sample rate; it must be supported by the provider and share a source with the audio the client actually converted. |
| `hotWords` | Optional | ASR bias words, not entering the polish prompt; the count, per-item rune count, and total rune count are all limited by capabilities. |
| `asrContextPlanned` | Optional | Second-pass resource negotiation: declares that this session will send `context.asr`. true = after the handshake the server waits up to 2s to accumulate audio as raw material for second-pass replay; false / absent = no waiting or accumulating, and `context.asr` lines serve only the polish guard and are not injected into the second pass. The semantics are "will attempt capture" rather than "will succeed". The Mac declares true if either capture switch (AX or OCR) is on; record-retry transcription is always false (no capture). |
| `polish` | Optional | **The presence of the object means polish is on**; omitted means ASR only. It is not a boolean. |

`polish` fields:

| Field | Required | Purpose and constraints |
|---|---|---|
| `provider` | Required when `polish` is present | Polish provider; together with `model` it must form a selection that exists in capabilities. |
| `model` | Required when `polish` is present | Polish model. The server does not choose a default model in place of an empty value. |
| `termExtraction` | Optional | `{provider, model}` of backend term extraction. When omitted the server takes the first item of the term-extraction capability list; an explicitly invalid one rejects the whole session. **The client does not send it** (omitted means the server falls back to the first caps item, the first-class path); the field is kept on the wire for other integrators to select explicitly. |
| `sceneContext` | Optional | When omitted the general polish template is used; when present, scene polish is used. Sending this field when the server has not broadcast `polishScenes` triggers `WS_CONFIG_INVALID`. |

`sceneContext` fields:

| Field | Required | Purpose and constraints |
|---|---|---|
| `scene` | Optional in the protocol; the Mac currently always sends it | Scene key: `ai` / `email` / `work-im` / `personal-chat` / `other`. An empty or unknown value is normalized to `other` by the server. |
| `appName` | Optional | Readable name of the frontmost app, used only as polish context. |
| `styleLevel` | Optional | Output style tier; omitted, an unknown value, or a tier unsupported by that scene all fall back to `formal`. The actual support matrix is per `polishStyleLevels` in capabilities, including the project's own `structured` tier. |
| `screenLines` | Optional | AX/OCR merged lines of the frozen window; the array index is the 0-based line number. The server truncates whole lines from the tail to a 20000-rune budget and then uses them for the line-visibility check of the prompt and the EDITS guard (the term-extraction input is the `context.asr` lines, supplied via a separate path). Non-AI templates do not consume screen fields. |

The protocol has no `textbox`, URL, or client-derived-terms fields. There is no session `variant` concept — the second pass is a default capability for the whole session. There is no client "want trace" request bit — diagnostic return is decided by a server environment switch (`Diagnostics.ContextTrace`, on for dev/test, off for prod). These must not be added back. Screenshots and the raw AX structure are also not uploaded; only the merged `screenLines` are.

### Binary PCM

After `opened` the client continuously sends raw PCM binary frames: s16le, mono, with the sample rate equal to `session.start.sampleRate`. The server's per-session cumulative limit is 32 MB.

- Sending a binary frame before `session.start`: fatal `WS_ORDER`.
- A binary frame arriving after `session.finalize`: ignored by the server and not passed to ASR. So the client must first stop capture and drain the audio pump, then finalize.
- Binary frames carry no `type` and no base64.

### `context.polish`

```json
{
  "type": "context.polish",
  "sceneContext": {
    "scene": "ai",
    "appName": "ChatGPT",
    "styleLevel": "structured",
    "screenLines": ["Late OCR line"]
  }
}
```

The channel is polish-only — it only replaces the polish scene snapshot and does not trigger term extraction (term extraction recognizes only `context.asr`). **The semantics are a full replacement (replace), not a field patch.** The server directly replaces the value from the session's `session.start.polish.sceneContext` with the new `sceneContext`; `scene`, `appName`, `styleLevel`, and `screenLines` omitted in the new frame are not inherited from the old value.

The receive window is ASR `streaming` and `finalizing`, until the server enters `polishing`:

- It may arrive after `session.finalize`, and as long as the polish freeze point has not been entered it still takes effect.
- A new `screenLines` affects only the line-visibility check of the polish prompt and the EDITS guard; term extraction is once per session with no revision and is unaffected by this frame.
- When polish is off, `sceneContext` is missing, the server has no scene template configured, or polish has already started, the server silently ignores it, sending no ACK and no error.
- The Mac currently sends it only when the AX/OCR lines of the same frozen snapshot arrive late, at most once per session.

Cross-end invariant: the Mac must keep the `resolvedSceneContext` already resolved by `SpeechSessionRequestBuilder`; late lines may only replace `screenLines` on a copy of this value and then send the full replacement. The message must not be reassembled from the raw settings or several scattered fields, otherwise the `styleLevel` already decided by capabilities and any configuration added in the future would be lost. If a true partial update is needed later, a new command with explicit patch semantics and field presence should be added, rather than changing the existing meaning of `context.polish`.

### `context.asr`

```json
{
  "type": "context.asr",
  "lines": ["Screen line 1", "Screen line 2"]
}
```

ASR context top-up (the entry of the term-extraction chain): the client's screen lines are the **only input** of backend term extraction — the extraction result has two consumers (the second-pass engine's bias vocabulary + the polish EDITS guard), and is completely separate from the polish chain's `sceneContext`, each sent independently. Line sources have priority: AX-derived lines (sent as soon as resolved) come first; when the AX terminal state is empty (capture failed / empty lines / switch off), OCR fallback lines are sent instead — only non-empty lines that OCR resolved successfully within 2.5s from capture start (a provisional client budget) are sent. Minimal shape — the array of lines is the entire payload (scene / appName are already in the opening snapshot and are not re-sent).

- **Independent of scene and polish switches**: the second pass is an ASR capability; AX lines can be sent as long as the client authorizes capture (`useAXApplicationContext` + Accessibility), and the OCR fallback lines depend on `useScreenOCRContext` + Screen Recording.
- **Trigger chain (unified dual engine)**: as soon as non-empty lines arrive, term extraction starts (once per session; later lines are silently ignored); only when extraction succeeds and is non-empty does the second-pass engine start (vocabulary = hot words ∪ terms, replaying all backlog audio) and race the first-pass dual engine; once the second-pass decode frontier catches up with the first pass, the first pass is killed on evidence. The value of sending early is that earlier extraction = earlier vocabulary. Extraction failure / timeout / empty result → no second pass is started, `final.secondPass` is empty, and the first-pass text is paid out directly.
- The server truncates whole lines by a rune budget (the same closure as the session-entry `screenLines`), truncating before extracting, with log metering from the same source.
- **best-effort**: the server silently drops bad frames and does not backfire on the main chain; the Mac side sends at most once, AX lines cut off at key-up, and OCR fallback lines relaxed to the session wrap-up (those landing within budget after key-up are still topped up, and late silent ignoring is covered by the server). Send failures are silent. Both sides record only line counts and character metering, not the original text (the privacy constraint is the same as scene capture).

### `session.finalize`

```json
{"type":"session.finalize"}
```

Means the client will send no more valid audio. The normal path sends it only once and with no other fields. After the server enters `finalizing` it waits for ASR's remaining results; on audio idle timeout the server also performs the same finalize on its own initiative.

## Server downstream events

The shape of the normal main chain is:

```text
opened → [speechStarted] → final* → utteranceEnded → [polishDone] → closed
```

Square brackets mean the condition exists, and `*` means zero to many times; `final` may be distributed before and after the client finalize, but all lie before `utteranceEnded`. A non-fatal `error` can be inserted into the main chain, while a fatal `error` immediately truncates it.

| Event | Fields | Meaning |
|---|---|---|
| `opened` | `sessionId` | UUID of the current WebSocket connection, used to correlate Mac dictation records with server logs; not a user ID. |
| `speechStarted` | none | The server first obtains evidence of human voice (VAD or the first recognition token). It may be absent and cannot serve as a guarantee of completion or of text. |
| `final` | `text` / `secondPass` / `secondPassTrace` | One final ASR original-text segment; when the second pass delivers in time, text is the second-pass text. The server sends only non-empty segments; the client accumulates all segments in order. `secondPass` (whole session): the second-pass recognition conclusion, with the vocabulary having a single source in the server `internal/metrics` — `used` (dual-engine race, second-pass text wins) / `missed` (race window exhausted, first-pass text used) / `engine_error` (second-pass engine connect/replay/run failed, first-pass text used) / `short_bypass` (recording shorter than `ShortUtterance.AudioMs`, settled as soon as the first-pass text arrives without waiting for the race window, first-pass text used). The second pass is always dual-engine; values outside this vocabulary are preserved faithfully. absent = the second pass was not triggered (no `context.asr` received, extraction failed/timed out/empty, or the server has no second pass configured), and the client attributes it using what it knows itself. The Mac persists the value of the last final with the dictation record, for statistics on trigger frequency and conclusion distribution. `secondPassTrace`: DEBUG side-by-side comparison of the two second-pass texts — delivered with the server diagnostic environment switch (on for dev/test, off for prod), decoupled from the polish switch. The client does not decode it (deeper observation goes through the server sessionId log chain, and observation is not added to the wire), and the key is silently ignored in the frame. |
| `utteranceEnded` | none | The ASR upstream has ended and all `final` have been delivered; term extraction and polish may still need to be awaited afterwards. |
| `polishDone` | see table below | Non-streaming, single-shot polish result. Sent only when `session.start.polish` is present. |
| `closed` | none | The server has delivered all normal results. The client completes the business on this and closes the WebSocket. |
| `error` | `code` / `message` / `fatal` | Stable business code, English diagnostic message, and whether the session is terminated. With `fatal=false` the main chain continues; with `fatal=true` the connection is dropped right after and there is no `closed`. |

`polishDone` fields:

| Field | Required | Meaning |
|---|---|---|
| `polished` | Always present when the result is non-empty | The final deliverable text. When polish fails it equals the concatenated original text of all `final.text` in this session; when the original text is empty the server may omit this key, and the Mac decodes it as an empty string. |
| `changed` | Required | Whether it changed relative to the ASR original text; sent explicitly even when `false`. Failure fallback is always `false`. |
| `status` | Required | `ok`: polish executed successfully, and whether it changed is per `changed`; `failed`: the LLM request or result parsing failed, and it fell back to the original text. A missing or unknown value is a protocol violation. |
| `errorCode` | Always present when status=failed | Failure reason code: `timeout` (polish ctx expired) / `upstream` (upstream network or non-2xx) / `no_choices` (response has no choices) / `finalize_fallback` (envelope parsing failed and fell back). The vocabulary has a single source in the server `internal/metrics`, from the same source as the `speech_polish_failed_total{reason}` metric; absent when `ok`. |
| `contextTrace` | Optional | Returned only when the server diagnostic environment switch (`Diagnostics.ContextTrace`, on for dev/test, off for prod) is on and the execution path produces diagnostics. **The client does not decode it** (the server-side delivery is kept unchanged, and offline replay evaluation is its active consumer). |

The server does not return `polishDone.original`; the Mac obtains the original text by concatenating all `final.text`. Token counts also do not go over the WebSocket and stay in server logs and tracing.

### `contextTrace` / `secondPassTrace` (server DEBUG surface)

Both are DEBUG observation surfaces controlled by the server environment switch (`Diagnostics.ContextTrace`, on for dev/test, off for prod). **The client does not decode them**: these keys appearing in a frame are silently ignored and the event shape is unaffected; the field details are not mirrored in client docs — the single source is §4 of `docs/ws-protocol-events.md` in the server repository `slashvibe_server` (`contextTrace.edits[]` is the audit contract `kept/reasons/softFlag/screenHit`). The two-text comparison block lives in `final.secondPassTrace`, not inside `contextTrace`.

## Errors and timeouts

| code | fatal | Trigger and subsequent behavior |
|---|---|---|
| `WS_HANDSHAKE_TIMEOUT` | true | `session.start` was not received within the handshake timeout after connecting. |
| `WS_ORDER` | true | A binary frame or another text command was received before `session.start`. |
| `WS_CONFIG_INVALID` | true | `session.start` JSON/required fields/model/language/sample rate/hot words/polish/scene/term-extraction selection is invalid. A malformed `context.polish` does not go through this error but is silently ignored. |
| `WS_FIRST_AUDIO_TIMEOUT` | true | No first audio frame for a long time after `opened`. |
| `WS_AUDIO_IDLE` | **false** | Audio frame interval timeout. The server first warns, then automatically finalizes, after which `final`, `utteranceEnded`, `polishDone`, `closed` can still be sent. |
| `WS_NO_SPEECH` | true | Audio has been continuously received but there has never been evidence of human voice; there is nothing to settle, so it terminates directly. |
| `WS_SESSION_TOO_LONG` | true | The server session watchdog or the upstream duration limit triggered. |
| `WS_BAD_AUDIO` | true | Audio frame errors such as a session's PCM exceeding 32 MB. |
| `WS_ASR_LIMIT` | true | ASR upstream balance, budget, or rate limit. This code is forwarded by the specific adapter. |
| `WS_ASR_UPSTREAM` | true | ASR connect, read/write, authentication, or other upstream error. |
| `WS_UNKNOWN_TYPE` | true | An unknown text frame type was received in the streaming phase. |

All durations follow `/v1/speech/capabilities.timeouts`: `handshakeMs`, `firstAudioMs`, `audioIdleMs`, `noSpeechMs`, `maxSessionMs`, `finalizeSettleMs`, `polishMs`. Two of these timeouts do not produce an `error` event:

- `finalizeSettleMs` expires: the server continues with the accumulated original text, sending `utteranceEnded`, then goes through polish and `closed`.
- `polishMs` expires: the server sends `polishDone(status=failed, polished=original text)`, then sends `closed`.

The `transport` (connection exception) and `internal` (server frame cannot be decoded or a field violates the contract) synthesized locally by the Mac are not backend `WS_*` codes; both enter the client state machine as a fatal `SpeechEvent.error`.

## Evolution rules

- `session.start.polish` is the master polish switch, and `polish.sceneContext` is the scene polish switch within it; do not add flat `polishProvider`, `polishModel`, or standalone boolean switches.
- `context.polish` is always handled as a full replacement. The sender holds one resolved `SceneContextPayload` value object, and must not let multiple asynchronous producers each own write access to `scene`, `styleLevel`, and `screenLines`.
- Normal completion recognizes only `closed`; `utteranceEnded` is only the end of an ASR sub-phase. Do not reintroduce a path that waits a fixed number of seconds and then publishes with a half-finished result.
- New events can be ignored by old Mac clients for forward compatibility; when adding or tightening required fields the Mac decoder and wire tests must be updated in sync. Currently a missing or unknown `polishDone.status` is explicitly converted to a client `internal` fatal error.
- When adding, deleting, or changing fields, the same change must sync both ends' codecs, the wire tests, and this document; server-internal algorithm details stay in the backend `ws/AGENTS.md` and are not to be copied here.

## Related

- Depends on: [[modules/Auth/backend-auth]]
- Related: [[modules/VoiceInput/overview]]
- Related: [[modules/VoiceInput/speech-runtime]]
- Related: [[modules/VoiceInput/voice-session-state]]
- Related: [[modules/VoiceInput/scene-routing]]
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/CloudSpeechSessionStarter.swift`
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/CloudSpeechSessionClient.swift`
- Implemented by: `Sources/SlashVibeDomain/Voice/SpeechSessionClient.swift`
- Implemented by: `Sources/SlashVibeDomain/Voice/SpeechEvent.swift`
- Implemented by: `slashvibe_server/apps/speech-api/internal/ws/`
