# Scene routing

When dictation starts, the client classifies the scene from the foreground app (ai / email / work-im / personal-chat / other) and captures screen context from two sources: lines read from the app's Accessibility (AX) tree, and lines recognized by OCR from one screenshot of the focused window. The lines go to two places:

- `context.asr`, which enhances recognition. AX lines go first; OCR lines are used only when AX has none.
- `screenLines` inside `sceneContext`, which feeds polish. It is one array: the AX lines, then the deduplicated OCR lines.

Capture is the same in every scene and ignores the polish switches; only the upload of `sceneContext` depends on them. The server selects the polish template by scene and style tier. Term extraction (triggered by `context.asr` lines, not limited to scenes, decoupled from the polish chain) has dual consumers for its output: the second-pass engine's bias vocabulary + the EDITS guard; the polish prompt carries only `screen_lines` (`screen_terms` / `term_sources` have been removed).

This document maintains only how the context is produced, merged and consumed. For the fields and full sequence of `session.start`, `context.polish` and `polishDone.contextTrace`, see the [ASR and polish WebSocket protocol](speech-websocket-protocol.md).

The source app and scene of the local record come from the same classification and do not depend on the polish switches; the browser URL is read only when the AX context switch is on and Accessibility is trusted. The `sceneContext` sent to the server still follows the polish and scene-awareness switches, and the local record adds no upload field. How the source is frozen, stored and drawn is in [source app and scene of a record](dictation-source-context.md).

## Data flow

```mermaid
flowchart LR
  KeyDown["key down"] --> Anchor["Freeze AX focused window → CGWindowID<br/>(exact binding; failure = no context + log)"]
  KeyDown --> AX["AX lines<br/>(every scene, starts before determination, depends only on the AX switch)"]
  Anchor --> Judge["Determine scene from bundleId and URL"]
  Judge --> OCR["Frozen window + Vision OCR<br/>(depends only on the OCR switch, decoupled from the polish chain)"]
  Judge --> Start["session.start + base sceneContext"]
  AX --> ASRCtx["context.asr (recognition enhancement, independent channel, at most once)"]
  AX --> Merge["Merge screenLines once both sources are ready"]
  OCR --> Merge
  Merge -->|catches start| Start
  Merge -->|misses start| Upd["context.polish full replacement<br/>(discarded after key-up)"]
  ASRCtx --> Extract["Server: term-extraction small model (once per session, parallel with ASR)"]
  Extract --> ASR["Server: term extraction succeeds → second-pass engine (vocabulary injected)"]
  Start --> ASR2["Server: ASR streaming (first pass always starts)"]
  Extract --> Freeze["Enter polishing: freeze lines+terms"]
  ASR --> Freeze
  Freeze --> Prompt["Single-field prompt (same snapshot)"]
  Prompt --> Polish["Polish + guard → polishDone<br/>(DEBUG attaches contextTrace)"]
```

| Side | Responsibility |
|---|---|
| Client | Scene determination, window freezing and OCR, AX capture, the upload of `context.asr` and of `screenLines`, the `session.start.asrContextPlanned` declaration (true when either capture switch is on), the capture switches and the Accessibility / Screen Recording checks (term-extraction model choice is not uploaded; the server falls back to the first caps entry) |
| Server | Holds and selects the 5 prompt templates, small-model term extraction, hallucination filtering, the `screen_lines` single-field prompt, the finalize guard, dual consumption of term-extraction results (second-pass vocabulary + guard) |

## Resolution and delivery of scene values

The schema and default semantics of wire fields are maintained by the [protocol overview](speech-websocket-protocol.md). This module owns two derived rules: the output style tier follows the capabilities matrix, and `screenLines` is one merged array with the AX lines first and the OCR lines after, carrying no source tag.

### Output style tier (per scene)

- **Storage**: one tier per scene in `polishStyleLevelByScene`; a missing key means `formal`, and the default is an empty map.
- **Resolution has one function**, `SpeechCapabilities.styleLevelForRequest(preferred:scene:)`. A preferred tier of nil or `formal` is omitted. When caps deliver no matrix (`polishStyleLevels` is nil or empty), the preferred tier is sent as it is. When caps deliver a matrix and the scene's available tiers do not include the preferred one, it is omitted. The client has no special case per scene; which scenes offer `structured` comes from caps.

### Delivery window semantics (single-snapshot invariant)

Key down runs a fixed order, and `session.start` waits for neither capture:

1. Freeze the window and remember the focused element (`captureCurrentTarget`).
2. Start AX capture. It looks only at the AX context switch (`useAXApplicationContext`); the collector checks Accessibility.
3. Classify the scene.
4. Start OCR capture. It looks only at the OCR switch (`useScreenOCRContext`).
5. Load caps and build `session.start`.

**AX chain**: the result feeds two paths as soon as it lands.

- `context.asr` sends all AX lines at once, without waiting for OCR: at most once per session, and never after key up.
- The same lines are also the prefix of `screenLines`.
- The OCR fallback of `context.asr` is released only when AX has no lines: the capture failed, the result was empty, the switch was off, or the capture was cancelled at key up.

**When the merged `screenLines` are sent**

- Preconditions: polish and scene awareness are both on, and both sources have finished. Finished includes failure and empty. When a switch is off, the client synthesizes a finished result with no lines, and the other source makes up `screenLines` alone.
- Both sources are ready before `session.start` is built: the merged lines go into `session.start`. The request builder drops `sceneContext` from the start frame when `caps.polishScenes` is empty; the lines are then not resent, and the `via=start` log line is still written.
- Otherwise the lines go after `opened` and before key up, through `context.polish`, which replaces the whole snapshot. This resend checks the two switches only; it does not check `polishScenes`.
- OCR results that finish after key up are left out of `sceneContext`.
- At most one upload per session.

**The OCR fallback of `context.asr`** is sent when three conditions hold: AX has no lines, the OCR result has lines, and no more than 2.5 seconds (`asrContextFallbackBudget`) have passed from the start of OCR capture to the moment the decision is made. It has no key-up deadline. There is no fallback when AX has lines. The log line `asr context sent source=ax` or `source=ocr` names the source.

**A resend carries capture data only**: `VoiceCaptureSessionRunner` keeps `sceneBaseContext` (`scene` and `appName`) and builds `SceneContextPayload(scene: base.scene, appName: base.appName, screenLines: merged)` for `replaceSceneContext(with:)`. `styleLevel` lives in `session.start.polish` and is fixed at the handshake. Re-assembling the scene or the app from raw settings on a resend is forbidden.

## Window freezing and OCR

- **Freeze point**: the window is frozen in `FocusedTextTranscriptPublisher.captureCurrentTarget()`, in the same capture as the delivery target. `CapturedFocusTarget` carries the `FrozenWindow`; the OCR adapter gets it through `FrozenWindowSource` and resolves no window itself.
- **Exact binding, no fallback** (`FocusedWindowBinder`): the frame of the AX focused window (`AXPosition` + `AXSize`) is compared with the on-screen windows of the same pid from `CGWindowListCopyWindowInfo`; a difference of at most 2 pt on every edge is a match. When no frame matches, the window's center point is hit-tested (`NSWindow.windowNumber(at:)`), and the window hit must belong to the same pid. When a step fails, this session has no visual context (`windowBindingFailed`) and a debug log records the reason. The capture never moves to another window or to the whole screen.
- **Single-frame capture**: macOS 14 and later use ScreenCaptureKit (`SCContentFilter(desktopIndependentWindow:)` + `SCScreenshotManager`), with the output sized to the pixel density of the window's display; macOS 13 uses `CGWindowListCreateImage` by the frozen windowID. The capture and the OCR each have an 8-second hang guard. Images live only in memory and are not written to disk or uploaded.
- **Vision OCR**: `.accurate`, revision 3, `usesLanguageCorrection=false`. The recognition languages are fixed to `zh-Hans` first and `en-US` second, whatever the dictation language: Vision decodes by list priority, and `en-US` first drops whole blocks of Chinese.
- **Block assembly** (`HostScreenLineBlockAssembly`, a pure function):
  1. Coarse filter: height at least 6 px, confidence between 0.4 and 1, at least 2 letters or digits.
  2. Cluster into rows, split a row into columns by gaps, and merge vertically adjacent columns that overlap horizontally into one block.
  3. Re-read each block once from its crop. The new text replaces the first-pass text only when an observation's center falls in the block and passes the coarse filter; otherwise the first-pass text stays.
  4. Filter: a block with fewer than 2 letters or digits, or with no letter at all, is dropped; inside a block, lines without a letter and timestamp lines are dropped. A leading symbol string is stripped from every line, and an isolated single character from a block's first line (icon residue).
- **Reading order**: top to bottom first, then to the right. The leftmost block is the anchor; blocks whose left edge is close to it are ordered by y, then the next group to the right is read. One block is one array element, and its lines are joined with `\n`.
- **Permission**: capture runs only when the OCR switch is on and Screen Recording is authorized, checked before every capture. It ignores the polish switches: the screenshot is taken even when polish and scene awareness are off, to feed the `context.asr` fallback. After a revoked permission the switch keeps the user's choice and capture is skipped with `permissionDenied`. A granted permission takes effect after the app restarts; see [permissions](../App/permissions.md).

## AX screen context

- **Capture chain**: capture runs serially in `AXCaptureActor`. Its inputs are the pid of the frontmost app and the focused element remembered at key down. The walk is a depth-first traversal with an explicit stack and a budget of 800 nodes or 0.3 seconds; one AX call times out after 0.25 seconds. When the budget runs out or a children read fails, the fragments collected so far are used. Each node gets one batch read of 9 attributes (role, subrole, value, title, description, placeholder, frame, position, size) and one children read.
- **Fragments**: only `AXStaticText` (its value) and `AXButton` (its title, else its description) produce fragments. The focused element is the input box, the composer, and is recorded as `ComposerAnchor`.
- **Two rendering paths, decided once per capture** (`VisualContextSelector.usesGeometry`): the geometric path is used when the composer's rect is valid and the text of fragments with a valid rect (positive width and height, and not the whole window) covers at least 80%. Otherwise the document-order path is used. With no text at all the result is nil and this session has OCR only.
- **Geometric rendering**
  - Row reassembly: a fragment belongs to the row when its vertical overlap with the row's last fragment is at least 50% of the shorter height. Within a row fragments are sorted by x; a gap over 3× the row height splits the row into two columns, and a gap over 0.35× the glyph height adds a space.
  - Regions are anchored on the composer rect. A row above the composer that overlaps it horizontally, or that carries a main landmark, is body; every other row is a sidebar hint; a row below the composer is discarded.
  - The body keeps StaticText text only. Sidebar hints take pure StaticText rows first, then rows with buttons, in document order, deduplicated against the body.
  - The body is cut to the first 1600 characters and the last 3200 characters, with the middle omitted; at most 50 hints are kept.
- **Document-order rendering**: only the StaticText fragments before the composer, in document order, filtered and cut to head and tail the same way. It has no line rects.
- **Filters**, the same for every app: longer than 2 characters, with at least one letter, without ⌘, and not a timestamp. Text equal to the composer's placeholder is excluded.
- **Quota**: `AIContextRecipe` defaults to 1600 / 3200 / 50 and applies to AX capture in every scene. Remote and bundled rules may both carry `aiContextRecipe`; when neither does, the compile-time default applies.
- **Gate and order**: capture looks at the AX context switch only. `lines` is already in upload order: body head, body tail, sidebar hints.
- **Only `lines` goes on the wire**: `lineRects` serves cross-source dedup and `omitsMiddle` stays local.

## Cross-source dedup

- Every app is treated the same. Merging happens in one place, `HostScreenLineMerger`, which returns one array with no separator.
- **One coordinate system**: the line rects of both sources are in AX global screen coordinates. OCR sub-line rects are converted on the way out of the adapter: the window origin is translated and the measured scale (image pixels / window points) is applied. When the window frame or the image size is zero there is no geometry, and only the text checks apply.
- **An OCR sub-line is deleted when any one check hits**:
  1. Whole line: equal to an AX line after trimming.
  2. Spatial overlap, with rects on both sides: its center lies in an AX line rect, or its overlap with an AX line rect is at least 50% of its own area.
  3. Whitespace-stripped substring: at least 12 characters after stripping whitespace, a substring of one AX line after stripping whitespace, and the match does not cut an ASCII identifier such as `src/identifiers.swift` in half.
- Only the sub-lines that hit are deleted from an OCR block; the others keep their text and order.
- The runner recomputes the merged array whenever a source lands (`refreshMergedContext`). `session.start` and `context.polish` consume that same array.

## Scene determination

- **The input is `bundleId` and `url` only.** The URL is read only for the browsers in `browserUrlReaders` (7 in the bundled rules), and only when the AX context switch is on and Accessibility is trusted.
- **How the URL is read**: through AX only. The `AXDocument` of the window or the web area comes first; the address bar is the fallback. The web page content is not entered. AppleScript is not used, so the Automation permission dialog never appears.
- **Priority** ai > email > work-im > personal-chat > other. Each pattern is a plain substring, compared with `contains` against the lowercased bundle ID first and then the lowercased full URL. The four pattern lists share no pattern, and no pattern is a substring of a pattern in another list. When an input hits two lists, the priority decides.
- An empty bundle ID matches nothing and only the URL is judged. With no hit the scene is `other`.
- **The product name** (`appName`) comes from `recognizedApps`, with a URL hit before a bundle ID hit.

## Rule sources: two layers in the same format

- Two sources share one JSON format: the bundled `scene-rules.json` and the remote `GET /v1/speech/scene-rules`.
- `RemoteSceneRulesSource` starts with the bundled rules in memory and pulls the remote rules after sign-in succeeds. The in-memory value has a 24-hour TTL; once it expires, the refresh runs in the background and the caller gets the old value at once. A remote request carries the ETag, and a 304 only renews the TTL.
- A remote failure keeps the in-memory value, which is the last remote rules, or the bundled rules when none has arrived. Failures are network errors, non-2xx responses, decode failures and `version` 0. `currentRules()` always returns valid rules and never throws.
- A missing or undecodable bundled file is a broken build and fails fast with `preconditionFailure`.
- The rule fields are `recognizedApps`, the four pattern lists, `browserUrlReaders` and `aiContextRecipe`. Unknown keys are ignored on decode.

## Server side: term extraction and prompt assembly

- **capabilities**: `termExtractionProviders` is broadcast independently (separate from the polish list); config section `TermExtraction` (providers / timeout / maxTerms / inputBudget guardrails, fail-fast validation, the first model is the default).
- **Screen-line budget**: the session entry (`toPolishScene`, the single choke point of session.start and context.polish) truncates frozen lines by whole-line rune budget (`polish.ClampScreenContext`, budget 20000, including lines that cross the budget) — prompt lines and the line-visibility check of the finalize guard consume the same lines and do not drift (the term-extraction input is the `context.asr` lines, truncated separately at the same server choke point).
- **Parallel term extraction**: when a WS session receives non-empty `context.asr` lines it starts the extraction task (once per session, no revision — later lines are silently ignored), in parallel with ASR streaming; cleanup cancels it. When extraction succeeds and is non-empty → triggers the second-pass engine (vocabulary = hot words ∪ terms, injection budget 3000 runes); on entering polishing `awaitExtraction` freezes the latest lines + terms and waits only for the extraction's own remaining deadline; timeout/failure → lines-only (terms empty, lines still go into the prompt), **no fallback to regex word splitting**.
- **Hallucination filter**: a candidate must find a character-exact span in the `context.asr` screen lines (case-sensitive, symbols kept, `\b` boundary semantics — `dev` inside `device` is not visible). The extraction request carries `response_format=json_object` (JSON mode constrains upstream output to valid JSON); server-side parsing still has a strict fallback — non-JSON / missing `terms` / trailing content degrades as an error, and extra fields on the object are tolerated (JSON mode does not guarantee schema). Rejected candidates are returned via `contextTrace.extraction.rejected` (`reason` is a stable English code) — a server DEBUG surface that the client does not decode.
- **prompt**: for the AI scene `context` contains only `screen_lines` (the index is the line number, from the polish frozen snapshot) — there are no `screen_terms` / `term_sources` fields; the vocabulary only feeds the server-side EDITS guard. The template declares that screen text is untrusted spelling evidence (a source of candidate spellings).
- **Diagnostic return**: the server returns the frozen lines and vocabulary, the actual route, extraction metering and the EDITS audit via an optional `contextTrace` (the client does not decode it; the server env-switch delivery is kept); for field definitions see the [protocol overview](speech-websocket-protocol.md).

### Server-side EDITS rewrite guard

| Current check | Description |
|---|---|
| `to` must actually appear in `screen_terms` or `screenLines` at word boundaries | Blocks hallucinated rewrites not on screen |
| The target word's skeleton rune count does not exceed 2× the original word | Blocks substitutions far longer than what was dictated |
| `from` must have an applicable landing spot in BASE | Candidates with nowhere to apply do not take effect |
| BASE itself writes screen words that were not dictated | Only diagnostics are recorded, and the whole result is not rolled back |

The guard has no homophone-rival veto and no component/near-sound alignment with the dictation. `contextTrace.edits` is a server DEBUG surface (audit contract: `kept/reasons/softFlag/screenHit`), not consumed by the client.

## Privacy boundary

**Invariant: raw scene data (full URL / screen lines / server trace) has only the exits below, and any new exit must be explicitly reviewed.**

| Exit | Form | Gating |
|---|---|---|
| payload upload | `polish.styleLevel` and `polish.sceneContext` (`scene` / `appName` / `screenLines`) | `sceneContext` needs `polishEnabled` and `scenePolishEnabled`, and going into `session.start` it also needs a non-empty `caps.polishScenes`. In `screenLines` the AX part is gated by `useAXApplicationContext` + Accessibility and the OCR part by `useScreenOCRContext` + Screen Recording, the same in every scene. Screenshots and the AX tree itself never leave this machine |
| payload upload (recognition enhancement) | `context.asr` (AX-derived lines first; when the AX final state is empty, OCR fallback lines — within the 2.5s budget from OCR capture start; the only raw material of the second-pass engine's `context.text`, not entering the polish prompt) | AX lines: only `useAXApplicationContext` + Accessibility; OCR fallback lines: `useScreenOCRContext` + Screen Recording. Both are independent of the polish / scene-awareness switches (the second pass is an ASR capability). AX lines share the same source as the sceneContext AX prefix block (the same capture) |
| derived-signal log | capture outcome and reason, rendering path, node / fragment / line counts, character counts, elapsed time; extraction metering on the server | Always available; raw text never enters logs |

The local record stores only the derived scene and source app; see [dictation-source-context](dictation-source-context.md).

Raw capture data has no local persistence exit; deeper observation goes through the server sessionId log chain.

## Related

- Depends on: [[modules/VoiceInput/voice-session-state]]
- Related: [[modules/VoiceInput/speech-websocket-protocol]]
- Related: [[modules/VoiceInput/overview]]
- Related: [[modules/VoiceInput/dictation-source-context]]
- Related: [[modules/VoiceInput/text-delivery]]
- Related: [[modules/App/permissions]]
- Implemented by: `Sources/SlashVibeDomain/Host/Voice/SceneRouting/`, `Sources/SlashVibeInfrastructure/Voice/SceneRouting/`, `Sources/SlashVibeInfrastructure/Voice/FocusedTextTranscriptPublisher.swift`, `Sources/SlashVibeApplication/Voice/VoiceCaptureSessionRunner.swift`, `Sources/SlashVibeApplication/Voice/DictationSourceResolver.swift`, `Sources/SlashVibeDomain/Host/Voice/SpeechCapabilities.swift`, `Sources/SlashVibeApp/Resources/scene-rules.json`
- Implemented by: `slashvibe_server/apps/speech-api/internal/polish/` (term extraction / three-field prompt / guard) and `internal/ws/` (parallel extraction / trace return; for the protocol see its AGENTS.md)
- Tests: `Tests/SlashVibeLogicTests/App/Voice/SceneRouting/` (classifier, rules source, selector, merger, collector, block assembly, request building, runner), `Tests/SlashVibeTests/Voice/SceneRouting/BundledSceneRulesTests.swift`, `Tests/SlashVibeLogicTests/App/Voice/VoiceScreenLineCaptureTests.swift`, `Tests/SlashVibeLogicTests/App/Voice/HostScreenLineBlockAssemblyTests.swift`
