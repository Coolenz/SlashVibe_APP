# Source app and scene of a record

A dictation record stores the source app at recording start and a coarse scene, for example `ChatGPT · AI`, `Gmail · Email`, `Slack · Work chat`. The source label and filter on the Records page and the source-app list on the Dashboard all read the same field on the record (`DictationRecord.sourceContext`).

## What the user sees

- A dictation written into an app normally carries a source. A delivery that only copies to the clipboard has no receiving app, so the source is left empty: the card shows no source and the filter groups it under "Source unknown". Text and audio are saved as usual.
- The source is fixed when recording starts. Switching apps later does not rewrite it, a retry keeps it, and a record is never backfilled from the current frontmost app.
- An app the rules do not recognize shows its real name, and the scene shows "Other".
- Recognition goes no further than the app and five scenes (AI, email, work chat, personal chat, other); it does not infer the email subject, the conversation or the project.

## Fields

`DictationSourceContext` has four fields, all from one identity capture at recording start:

- `bundleIdentifier`: the bundle id of the source app. Without a valid bundle id the whole source is nil.
- `appName`: a matched product rule first, for example Gmail inside a browser; a browser page that matches no rule is named by its host, without path, query or fragment; a native app by its macOS display name.
- `scene`: reuses `Scene`; `other` means no finer category matched.
- `matchedBy`: what the classification was based on: bundle id, URL, or the fallback.

No field stores the full URL, the window title, on-screen text, account tokens, or project and conversation ids.

## Capture rules

1. The identity is read from the frontmost app in the session's capture step (`captureAppIdentity`); app switches afterwards do not rewrite the record. The delivery target is recorded separately by the delivery module; see [text-delivery](text-delivery.md).
2. Identity capture is independent of the polish switch. The browser URL is read only when the user has turned on AX context and Accessibility is authorized; with it off, or on a read failure, the app identity is still kept. Reading the bundle id needs no Screen Recording permission.
3. The local record and the scene classification use the same identity capture and do not walk the AX tree again. The scene context sent to the server still follows the polish and scene-awareness switches, and the local record adds no upload.
4. Every async return checks the session generation, so a late result from the previous session cannot land in the next one.
5. A capture or classification failure does not block recording, recognition or writing; the source is treated as missing.

## Storage and boundary

The source is stored locally in the `dictation_records` table, in four nullable columns: `source_bundle_identifier`, `source_app_name`, `source_scene`, `source_match_source`. Rows without a source are NULL. The source is deleted together with the record, is not uploaded, and is not backfilled.

## Icons

`SourceApplicationLabel` provides the source icon and is shared by the Records page and the Dashboard.

- Native apps use their real Mac icon, looked up by bundle id through `NSWorkspace`.
- Recognized Google products use bundled official icons, 11 in total: Gmail, Docs, Sheets, Slides, Drive, Calendar, Meet, Chat, Forms, Keep and Gemini.
- Other recognized websites fetch `https://<host>/favicon.ico` on demand. `WebsiteFaviconLoader` uses an ephemeral session with a 5 s request and 8 s overall timeout, accepts at most 512 KB, and caches on disk for 7 days. When nothing can be fetched, the label shows text only and never borrows the browser's icon.

## Related

- Related: [[modules/VoiceInput/dictation-records]]
- Related: [[modules/VoiceInput/scene-routing]]
- Related: [[modules/VoiceInput/text-delivery]]
- Implemented by: `Sources/SlashVibeDomain/Host/Records/DictationSourceContext.swift`, `Sources/SlashVibeApplication/Voice/DictationSourceResolver.swift`, `Sources/SlashVibeInfrastructure/Voice/SceneRouting/SceneEnvironmentCaptureAdapter.swift`, `Sources/SlashVibeApp/Features/Records/SourceApplicationLabel.swift`
- Tests: `Tests/SlashVibeLogicTests/App/Voice/DictationSourceCaptureTests.swift`
