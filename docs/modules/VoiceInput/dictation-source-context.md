# Source software and scene of transcription records

## What the user can see

When a recording is written into software normally, the source software and a coarse scene category are saved, for example `ChatGPT · AI`, `Gmail · Email`, `Slack · Work chat`. A delivery that is only copied to the clipboard has no software recipient, so the record's source is left empty, no software name/icon is shown, and it does not count toward recently used software; the transcription text and audio are still saved normally. The Dashboard's source apps and recently used software, and the Records source-app filter and record labels, all read the same fact saved on the record.

Records without a source show "Source unknown". The source is never backfilled from the current foreground software, no data is fabricated, and nothing defaults to ChatGPT. Unrecognized software still shows its actual software name; the scene shows "Other", and the fallback category is not presented as precise recognition.

The recognition covers only the software and five scene categories: AI / email / work chat / personal chat / other. It cannot reliably infer "email subject or body", "specific chat session", or "file or project in an editor"; such finer-grained information is not captured.

## Domain data

```swift
public struct DictationSourceContext: Sendable, Equatable {
    public let bundleIdentifier: String
    public let appName: String?
    public let scene: Scene
    public let matchedBy: SceneMatchSource
}
```

- `bundleIdentifier`: the identifier of the external target software at recording trigger. When a valid software identifier cannot be obtained, the whole context is nil and the UI shows source unknown.
- `appName`: the product name identified by rules takes priority (e.g. Gmail in a browser); otherwise the macOS display name of the target software is used. It is not a global live name.
- `scene`: reuses `Scene`; `other` means no finer category was matched.
- `matchedBy`: reuses the Bundle ID / URL / fallback fact; no fabricated confidence is used.
- `DictationRecord` has `sourceContext: DictationSourceContext? = nil`.
- `AppIdentity` has an optional `displayName: String? = nil`, for the display name of software not listed in the rules.
- `SceneEnvironmentCapturing` has an entry that turns off browser URL capture; the protocol default implementation returns only the software identifier when URL is off, and the real Adapter avoids AX URL reads entirely.
- No field stores the full URL, window title, on-screen body text, account token, or project / session ID.

Code paths: `Sources/SlashVibeInfrastructure/Voice/SceneRouting/SceneEnvironmentCaptureAdapter.swift`, `Sources/SlashVibeDomain/Voice/SceneRouting/DefaultSceneClassifier.swift`, `Sources/SlashVibeApplication/Voice/VoiceCaptureSessionRunner.swift`, `Sources/SlashVibeApplication/Voice/VoiceSessionCompletion.swift`, `Sources/SlashVibeApplication/Records/DictationHistoryCoordinator.swift`, `Sources/SlashVibeInfrastructure/Storage/AppDatabaseMigrator.swift`.

## Capture and state constraints

1. The source PID / Bundle ID / display name is fixed at the target capture point when speech starts, and later software switches do not rewrite this record. The implementation reuses the frozen target of `FocusedTextTranscriptPublisher`, avoiding a mismatch caused by independently reading the foreground again.
2. Software identity capture is independent of the polish switch. Web fine-grained classification is attempted only when the user has enabled AX context and Accessibility is authorized; with context off or a read failure the software identity is still kept, and Screen Recording permission is not required to obtain the Bundle ID.
3. The same identity snapshot is used for the local record and the existing scene determination; the AX tree is not traversed again. The server-side scene context still obeys the polish / scene-awareness switches, and the local record adds no upload.
4. All async returns check the session generation. A late capture from the previous session cannot overwrite the next session; cancel, retry and starting a new session clean up correctly.
5. A capture or classification failure does not block recording, transcription or text writing; it returns a missing source per the best-effort contract. Missing resource / database migration failures use the explicit error path.
6. Success, too-short, audio-failure and empty-recording cases all pass through the same sourceContext; cancel and the terminal states that write no record still add no record. A retry keeps the source of the original recording and does not switch to the foreground software at retry time.

## Local storage and backend boundary

The source is stored locally: `VoiceSessionCompletion` passes through the optional source → History Coordinator creates the record → SQLite migration v7 adds four nullable TEXT columns: `source_bundle_identifier`, `source_app_name`, `source_scene`, `source_match_source`. Rows without a source stay NULL; a new record with no source uses the empty-string encoding of the existing SQLite binding and decodes to nil. Queries and retry return values both decode the source fields; unknown / corrupt enums return an explicit persistence error.

This needs no new database, API or authentication on the backend. Local records are on this machine, and the source metadata is removed together with the record's deletion / eviction. It is not uploaded automatically and records are not backfilled with a source.

Two cases would need backend cooperation:

- **Remote rule fix**: `GET /v1/speech/scene-rules` should likewise include the `chatgpt.com → ChatGPT` name rule and the Google product fine-grained rules (Sheets / Slides / Forms / Keep); the existing `AuthenticatedURLSession` handles login and refresh, and no new authentication or database structure is needed.
- **Account sync / operations statistics**: only when cross-device restore or upload is separately requested would server-side record metadata, user ownership and an API be added; identity is determined after validation of the existing JWT, and a client-submitted userId cannot be trusted.

## Icon strategy

Native apps use the real Mac icons; Google web scenes use the bundled official icons; other web pages use the Chrome icon; no dynamic favicon is hooked up.

`SourceApplicationLabel` is shared by the Dashboard, Records labels and source filter. Native software prefers `NSWorkspace.urlForApplication(withBundleIdentifier:)` + `icon(forFile:)`; Google web pages use the bundled SVG as is according to the recognized product name; unknown web pages use the local Chrome icon, and when Chrome is not installed use the bundled icon exported from a local Chrome. A missing source shows the system generic app icon and "Source unknown", and no software source is faked.

11 official Google icons are bundled: Gmail, Docs, Sheets, Slides, Drive, Calendar, Meet, Chat, Forms, Keep and Gemini. At runtime no website / favicon request is made; the official web assets are bundled.

The feature writes no user settings: it does not turn off polish / AX, and does not end a recording because of a software switch.
