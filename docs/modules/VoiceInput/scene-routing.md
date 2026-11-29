---
doc_type: architecture
status: accepted
project: slashvibe
scope: system
module: VoiceInput
tags:
  - speech-runtime
  - scene-routing
  - screen-capture
---

# Scene routing (context-aware smart dictation)

When dictation starts, the client determines the scene from the foreground app (AI / email / work IM / personal chat / Others). There is no AI special case in capture: AX-derived lines feed second-pass recognition via `context.asr` immediately after parsing completes (independent of the polish chain), and are merged with the OCR lines of the frozen focused window into **one** `screenLines` array sent up with `sceneContext` (with the polish chain on, all scenes apply); when the AX final state is empty, OCR lines fall back into `context.asr` (within a 2.5s budget from capture start, relaxed at key-up). The server selects the polish template by scene and style tier. Term extraction (triggered by `context.asr` lines, not limited to scenes, decoupled from the polish chain) has dual consumers for its output: the second-pass engine's bias vocabulary + the EDITS guard; the polish prompt carries only `screen_lines` (`screen_terms` / `term_sources` have been removed).

This document maintains only how the context is produced, merged and consumed. For the fields and full sequence of `session.start`, `context.polish` and `polishDone.contextTrace`, see the [ASR and polish WebSocket protocol](speech-websocket-protocol.md).

The source record reuses the same determination and is independent of the polish switch; the web URL is read only when AX context is on and authorized. The server-side scene payload still obeys the polish and scene-awareness switches; the local record adds no upload fields. For the boundaries of source freezing, persistence and icons see [transcription source software and scene](dictation-source-context.md).

## Data flow

```mermaid
flowchart LR
  KeyDown["key down"] --> Anchor["Freeze AX focused window → CGWindowID<br/>(exact binding; failure = no context + log)"]
  KeyDown --> AX["AX body/history clue lines<br/>(all scenes, before determination, depends only on the AX switch)"]
  Anchor --> Judge["Determine scene bundleId+URL"]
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
| Client | Scene determination (purely local contains matching), window freezing and OCR, upload of `screenLines` / `context.asr`, the `session.start.asrContextPlanned` declaration (true when either capture switch is on), privacy switches and Accessibility / Screen Recording authorization (term-extraction model choice is not uploaded; the server falls back to the first caps entry) |
| Server | Holds and selects the 5 prompt templates, small-model term extraction, hallucination filtering, the `screen_lines` single-field prompt, the finalize guard, dual consumption of term-extraction results (second-pass vocabulary + guard) |

## Resolution and delivery of scene values

The schema and default semantics of wire fields are maintained by the [protocol overview](speech-websocket-protocol.md). This module owns only two derived rules: the output style tier must be ruled by the capabilities matrix; `screenLines` is a single merged array with AX blocks first and OCR lines after, carrying no source tags.

### Output style tier (per scene)

- **Storage**: `VoiceInputSettings.polishStyleLevelByScene: [Scene: StyleLevel]` — one tier per scene, a missing key / formal = the formal tier. `structured` can be opened to any scene by the server matrix, and currently AI is formal + structured. No model ID is hard-coded at the factory, and the style-tier default is an empty map.
- **Resolution (single source `SpeechCapabilities.styleLevelForRequest(preferred:scene:)`)**: preferred nil/formal → omitted; the client has no scene special cases. Matrix not broadcast → pass preferred through; matrix broadcast and the scene's available tiers do not include preferred → omitted (the same convention as the server returning formal for a missing tier; the client does not proactively send a value known to be unsupported).

### Delivery window semantics (single-snapshot invariant)

Key-down freezes the window and starts two capture chains, fully parallel with scene determination, caps loading and the WS handshake; `session.start` **is not blocked for either capture**.

**AX chain (all scenes, started before determination)**: depends only on `useAXApplicationContext` (+ Accessibility authorization, no AI special case, not dependent on the polish chain). It is uploaded via `context.asr` as soon as parsing completes (without waiting for OCR — earlier arrival means earlier term extraction and earlier second-pass vocabulary injection), at most once, with a key-up deadline; the same lines also serve as the AX prefix block of the sceneContext merged array — **one capture, two consumers**. When the AX final state is empty (capture failure / empty lines / switch off), the **OCR fallback** of `context.asr` is unlocked (see below).

**OCR chain, two consumers (polish merged lines + context.asr fallback)**: capture start depends only on `useScreenOCRContext` (+ Screen Recording, decoupled from the polish chain — symmetric with the AX chain); the sceneContext merged delivery still requires the polish chain on (the `sceneBaseContext` guard) and happens **after both sources are ready** (AX parsing + OCR parsing, including failure/empty): if both are ready before the start frame is built, they merge into start (`atStart`); otherwise the merged array of the **same frozen snapshot** is sent later via `context.polish`; results completed after key-up are not uploaded in sceneContext (`droppedAfterKeyUp`). At most one upload of lines per session. context.asr fallback: when the AX final state is empty, non-empty lines OCR successfully parsed within 2.5s of capture start (a tentative client budget) are uploaded via `context.asr`, not subject to the key-up deadline (a short session that lands before wrap-up can still be sent late; the server silently ignores late lines arriving after the engine starts); when AX has lines there is no fallback (source priority, metered by `asr context sent source=ax|ocr`). Turning off either sub-switch synthesizes a "resolved with no lines" final state (the same semantics as the degraded path on capture failure), and the other source can alone make up the uploaded `screenLines`.

The wire semantics of `context.polish` is full replacement; see the [protocol overview](speech-websocket-protocol.md). Application stores only the complete `resolvedSceneContext` produced by `SpeechSessionRequestBuilder.makeRequest`; a late resend replaces only `screenLines` on a copy of that value via `replacingScreenLines(with:)`, then calls `replaceSceneContext(with:)`. It is forbidden to store it in parts or re-assemble the payload from the original scene/app/settings.

## Window freezing and OCR

- **Linearization point**: the same point at which `FocusedTextTranscriptPublisher.captureCurrentTarget()` captures the paste target; the `CapturedFocusTarget` extension carries `FrozenWindow`.
- **Exact binding (no fallback)**: the AX focused window frame (`AXPosition`+`AXSize`) is exactly aligned with the `kCGWindowBounds` of the same-pid entry from `CGWindowListCopyWindowInfo`; or a hit-test of the AX window's center point with `NSWindow.windowNumber(at:)`. Failure of any step = this session explicitly has no visual context + one failure-reason log; it does not capture the whole screen, capture another window, or guess by pid+z-order.
- **Single-frame capture**: macOS 14+ goes through ScreenCaptureKit (`SCContentFilter(desktopIndependentWindow:)` + `SCScreenshotManager`); macOS 13 uses `CGWindowListCreateImage` by the frozen windowID. Images live only in memory and are not written to disk or uploaded.
- **Vision OCR**: `.accurate`, revision 3, `usesLanguageCorrection=false`, fixed `zh-Hans` first with `en-US` as a supplement, not following the dictation language. Recognized fragments are clustered into paragraph blocks, re-read per block after cropping, and then noise, timestamps and line-start icon residue are filtered.
- **OCR reading order**: vertical-first — paragraphs whose left edges are roughly aligned are output continuously from top to bottom, then the next group to the right is read, avoiding interleaving of multi-column content because of whitespace between paragraphs; small indentation / coordinate jitter is tolerated, and whole-window panel recognition is not done. Each paragraph is still one array element, multiple lines within a block are joined with `\n`, and within a line it goes left to right; a whole column is not merged into one crop box. The AX prefix, upload format and source line-number rules are unchanged.
- **Permissions**: Screen Recording strongly depends on the `useScreenOCRContext` switch (see the [system permissions list](../SlashVibeApp/permissions.md)); capture is decoupled from the polish chain — screenshots are taken even when polish / scene awareness is off (to feed the `context.asr` fallback decision). Successful authorization requires an app restart to take effect, and revocation reconciliation turns it back off.

## AX screen context

- **Capture chain**: key-down focused element (`CapturedFocusedElementSource`) + frontmost pid → a landmark-stack DFS inside `AXCaptureActor` (800 nodes / 0.3s budget) produces `[HostScreenTextFragment]` (with element frame) + a geometric `ComposerAnchor` → `VisualContextSelector.render` produces `HostScreenTextContext` (ordered lines + line-level rects + a middle-omission marker). Each node does one `AXUIElementCopyMultipleAttributeValues` batch read of 9 attributes (role/subrole/value/title/description/placeholder + AXFrame/Position/Size) + one children read; IPC drops from ~7 per-attribute calls to 2. Coordinates use AX global screen coordinates, self-consistent within one capture.
- **Degradation ladder (one verdict per capture)**: Tier decision = the composer anchor rect is valid and the text coverage of fragments with valid rects (positive width/height and not the whole window) ≥ 80%. Tier 1 uses geometric rendering; otherwise, if there is text, Tier 2 tree-order fallback is used (StaticText in document order + basic predicates + head/tail truncation, no line-level rects); with no text / a read failure it returns nil (including the WeChat form) and goes through the existing pure-OCR path. The log reason token carries the tier attribution, and there is no per-app branch.
- **Geometric rendering (Tier 1)**: line reassembly (same line if vertical overlap with the last fragment in the line ≥ 50% of the smaller height; within a line sort by x, split columns when the gap > 3× line height, add a space at word-boundary gaps; multi-line fragments are split after becoming independent lines). Region classification is anchored on the composer rect: horizontally overlapping the composer and above it = body, with the main landmark one-way reinforcing it to body; horizontally separated vertical columns = sidebar clues; below the composer is discarded. Body takes only in-line StaticText (buttons stripped); the clue pool prefers StaticText and falls back to button lines, in document order, with exact cross-pool dedup against the body within quota.
- **Text predicates (app-independent and deterministic only)**: placeholder exclusion, timestamp patterns, containing a ⌘ shortcut, no-letter symbols, >2 characters. The head/tail/hints three-pool split is internal selector policy and does not enter the domain contract.
- **Quota**: `AIContextRecipe` defaults to head 1600 / tail 3200 / clues 50 (tuning is an independent knob that remote scene-rules can deliver, to be touched only after end-to-end net benefit measurement shows a direction).
- **Gating and two-way consumption**: all scenes, depends only on `useAXApplicationContext` (+ Accessibility authorization); `context.asr` takes all lines exclusively, and `lines` also serve as the prefix block of the sceneContext upload array.
- **Merge contract**: `HostScreenTextContext.lines` (order = upload order: body head, tail, clues) is placed before the deduplicated OCR lines by `HostScreenLineMerger`; the index is the line number (line numbers are used only for AX/OCR source annotation).
- **Rendered result retained locally only**: `HostScreenTextContext` enters only the DEBUG debug snapshot (`axLines` + `axOmitsMiddle`; the old axHeadLines/axTailLines/axHintLines keys are ignored by the decoder), and what goes on the wire is `lines`.

## Cross-source dedup

Enabled uniformly for all apps (no bundle ID allowlist). The line rects of the two sources share one canonical coordinate system — AX global screen coordinates (top-left origin, points); OCR sub-line rects are converted into that domain at the adapter exit (window-origin translation + measured scale = image pixels / window points, covering Retina / 1x / system default output; when the window frame or image is degenerate there is no geometry as a whole). Each OCR line is judged against the AX lines, and a hit on any one deletes that OCR sub-line:

1. **Spatial overlap** (both sources' line rects available): the OCR sub-line's center point falls inside an AX line rect, or the overlap area accounts for ≥ 50% of the OCR sub-line;
2. **Exact whole line**: equal to some AX line after trim;
3. **Whitespace-stripped substring**: after stripping whitespace ≥ 12 characters, a substring of the AX text, with intact ASCII identifier boundaries (tokens such as `src/identifiers.swift` cut in the middle are not deleted).

A mixed OCR block deletes only the hit sub-lines, and unique sub-lines keep their original text and order; an OCR block with no AX basis is kept as is. Fuzzy edit-distance matching (trigram positioning + banded DP) is not used: in replay it contributed only 15% of deletions and was the only source of semantic mis-deletion.

The OCR-side re-read quality gate is enabled unconditionally for all apps: a re-read fragment must pass the box-center check and coarse filter (height ≥6px, confidence finite and ∈ [0.4, 1], ≥2 letters/digits), and when all fail it falls back to the qualified first pass. The OCR assembly exit carries line-level rects (block alignment / sub-line rects) for spatial dedup and DEBUG consumption. The final 0.7/0.8 threshold calibration, XY-cut partitioning and re-read consistency scoring are not used; they would come into play only if fixture acceptance finds AX/OCR cannot match in the same region (inaccurate boxes, counting only when they still do not match after the coordinate domains are unified).

The Runner caches the merged array via `refreshMergedContext` when source results change, and start, context.polish and DEBUG consume the same array.

## Scene determination

- **The determination input is only `bundleId` + `url`** (the URL is read only for browsers in the rules; web area `AXDocument` → address bar fallback; AppleScript is forbidden to avoid the Automation TCC dialog).
- Priority `ai > email > work-im > personal-chat > other`, contains hard matching stops at the first hit; mutual exclusivity of the four rule sets is locked by the bundled rules integrity test (`BundledSceneRulesTests`).
- Pattern style: bundleId or hostname; when bundleId is missing only the URL is judged, and with neither it is `other`.

## Rule sources: two layers in the same format

- The **bundled `scene-rules.json`** (offline fallback) and **remote `GET /v1/speech/scene-rules`** (in-memory TTL 24h + ETag/304) use the same JSON format; on remote failure it degrades to the bundled one.
- The rules serve scene determination and AI quota: `recognizedApps` / `aiPatterns` / `emailPatterns` / `workImPatterns` / `personalChatPatterns` / `browserUrlReaders` / `aiContextRecipe`. There is no `nearbyContentRecipes` section; leftover remote keys are ignored.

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
| payload upload | `polish.sceneContext` (`scene` / `appName` / `styleLevel?` / `screenLines`) | `polishEnabled` + `scenePolishEnabled`; the AX/OCR segments of `screenLines` are gated respectively by `useAXApplicationContext` + Accessibility and `useScreenOCRContext` + Screen Recording (all scenes, no AI special case). Screenshots and the AX tree itself never leave this machine |
| payload upload (recognition enhancement) | `context.asr` (AX-derived lines first; when the AX final state is empty, OCR fallback lines — within the 2.5s budget from OCR capture start; the only raw material of the second-pass engine's `context.text`, not entering the polish prompt) | AX lines: only `useAXApplicationContext` + Accessibility; OCR fallback lines: `useScreenOCRContext` + Screen Recording. Both are independent of the polish / scene-awareness switches (the second pass is an ASR capability). AX lines share the same source as the sceneContext AX prefix block (the same capture) |
| derived-signal log | determination result / line count / character count / extraction metering | Always available; raw text never enters logs |

Raw capture data has no local persistence exit; deeper observation goes through the server sessionId log chain.

## Related

- Depends on: [[modules/VoiceInput/speech-runtime]]
- Related: [[modules/VoiceInput/speech-websocket-protocol]]
- Related: [[modules/VoiceInput/overview]]
- Related: [[modules/SlashVibeApp/permissions]]
- Implemented by: `Sources/SlashVibeDomain/Voice/SceneRouting/` (determination / rules / the `HostScreenLineSource` contract / `ServerContextTrace` / voice-ax-spatial's `VisualContextSelector` geometric quota chain and `HostScreenLineMerger` spatial dedup)
- Implemented by: `Sources/SlashVibeInfrastructure/Voice/SceneRouting/FrozenWindow.swift` (exact binding) and `VisionHostScreenLineCaptureAdapter.swift` (single frame + OCR + line-level rects); `AXTextFragmentCollector.swift` + `AXCaptureActor.swift` (geometry capture); `FocusedTextTranscriptPublisher.swift` (freeze linearization point + focus anchor)
- Implemented by: `Sources/SlashVibeApplication/Voice/VoiceCaptureSessionRunner.swift` (delivery window semantics + AX capture task)
- Implemented by: `slashvibe_server/apps/speech-api/internal/polish/` (term extraction / three-field prompt / guard) and `internal/ws/` (parallel extraction / trace return; for the protocol see its AGENTS.md)
