---
doc_type: architecture
status: accepted
project: slashvibe
scope: module
module: VoiceInput
tags:
  - dictation-records
  - storage
---

# Dictation Records

Local dictation history = clipboard history + a transparency log. Each dictation session is recorded in one of five states (including the empty-recording state), with the recording time span, original text, polished text and recording audio; data stays on this machine (shared SQLite + audio files) and never leaves the device. **Only the most recent N entries are kept** (audio is the bulk of disk usage): 100 in release; 1000 in DEBUG internal builds. Audio is kept per record for playback and checking.

The client has no diagnostic or feedback surface: deep observation goes through the server sessionId log chain (`server_session_id` persistence is kept), and nothing is persisted locally for feedback or diagnostics. Orphan tables left in older DEBUG databases are not dropped and take no part in reads or writes. The server's DEBUG downlink (environment switch) is kept — the client does not decode it, so it is unaffected.

## Five user-visible states

| State | Stored shape | Audio | What the user can do |
|---|---|---|---|
| Recording too short, discarded (`discardedTooShort`) | `rawText=""` + no audio | Discarded | Sees the record and knows "that attempt did not go through" |
| Transcription failed, pending (`failedPendingRetry`) | `rawText=""` + has audio | **Kept** | Play back the audio to investigate + manual retry |
| Empty recording (`emptyRecording`, a variant of pending) | `rawText=""` + `no_speech=1`, or the audio is a placeholder shell (`audio_bytes` ≤ 44-byte WAV header) | **Kept** (0-byte capture keeps only the header shell) | Play back to check "whether nothing was really said at the time"; no retry entry (replaying silence is bound to be ineffective), and a one-line muted copy guides checking the microphone/headphones and dictating again |
| Recognition interrupted (`recognitionInterrupted`, a variant of pending) | `interrupted=1` (`rawText` may carry the first-half final text before the interruption) + playable audio | **Kept** (full recording, including the part spoken after closed) | Playback + manual retry (replays the full audio, and the first-half text is overwritten by the full text after a retry) |
| Successfully transcribed (`delivered`) | Has text | Kept | Clipboard history: take/copy/play back anytime |

The recognition-interrupted state (`recognitionInterrupted`) comes from the stop settlement after the server `closed` marker during recording (uplink stall / upstream stream break, see [capture-settlement](capture-settlement.md) "Settlement rules"): no text is pasted (a half text pasted silently would be taken as a complete result); the failure card is linked to the save result, and when the audio is playable the "Recording saved" variant is shown (for tiering rules see [voice-session-state](voice-session-state.md) "Exception mapping"). The half text makes no promise — it is overwritten by the full text after a successful retry.

**Terminal states that are not recorded** (transparency is carried by the overlay's immediate hint, to avoid flooding):

- The user cancels actively (overlay × / button 2) — not the result of a transcription attempt.
- No speech detected but the header shell was not written to disk (the recording bypass not enabled / write failed) — no trace carrier.
- Failure occurring before the audio is written to disk (permission denied, capture start failed) — no retryable carrier.

The empty-recording state (`emptyRecording`) covers three kinds of "no usable speech" sessions with a consistent scope: empty capture (input source missing, no data and only the header shell kept), a server `WS_NO_SPEECH` verdict (capture had data but ASR found no speech), and `discardedEmpty` (the server wrapped up normally but the text is empty). The latter two keep the audio in full for playback checking; none of the three has a retry entry. The `WS_NO_SPEECH` verdict and `discardedEmpty` show "No speech detected, please check the microphone"; an empty capture keeps the failure-tier copy but dwells for 2.8s. The empty recording overrides the recognition-interrupted marker (replaying silence is ineffective, and a shell audio has no content worth keeping).

State is not stored in a separate column and is derived from content: has text and not interrupted = successfully transcribed; `interrupted=1` and audio playable = recognition interrupted; no text but has audio = failed pending (where `no_speech=1` or `audio_bytes` ≤ 44-byte WAV header = empty recording, which takes priority over the interrupted marker); neither = too-short discarded entry. An `audio_bytes` of -1 is treated as having audio and derives back to failed pending. `attempt_count` records the manual retry count; `interrupted` is always reset to 0 on a retry transition (the retry session's outcome overrides the original outcome).

**Boundary compliance**: polish failure falling back to delivering the original text = successful transcription (no "has ASR but no LLM" intermediate state); the breakdown of failure causes exists only in diagnostic logs, while the UI uses the uniform "Voice input failed" copy and carries the "Recording saved" variant per the save result; the record list is a log, isolated from the overlay's immediate state feedback.

## Data and storage

| Layer | File | Responsibility |
|---|---|---|
| Domain | `Sources/SlashVibeDomain/Records/` | `DictationRecord` / `DictationRecordStatus` (derived) / `DictationRecordStore` / `DictationAudioPCM`, the recording and playback protocols, cap constants (DEBUG 1000 / release 100) |
| Infrastructure | `Sources/SlashVibeInfrastructure/Records/` | `SQLiteDictationRecordStore` (table + paired cleanup of audio files + `updateRecord` + `loadAudioPCM` WAV parsing), `WAVDictationAudioRecorder`, `AVDictationAudioPlayer` |
| Application | `Sources/SlashVibeApplication/Records/` | `DictationHistoryCoordinator` (B1.5 mapping + manual retry orchestration), `DictationTranscriptionRetryEngine` (one-shot retry transcription) |
| App | `Sources/SlashVibeApp/Features/Records/` + `Composition/` | "Records" page UI, `RecordsComposition`, SpeechComposition injecting the retry engine |

- **Table**: `dictation_records` (shared `AppSQLiteDatabase`, schema registered in `AppDatabaseSchema+Records.swift`). Nullable columns are stored as empty strings and normalized to nil on the read side.
- **`duration` semantics**: the duration shown for the record — with audio on disk it is the measured audio duration (PCM bytes converted by sample rate, from the same source as playback); with no audio or only the header shell it takes the recording duration (capture start → stop intent); with neither it falls back to the settlement wall clock (including handshake and wrap-up waiting). The priority is decided at a single point by `VoiceSessionCompletion.recordDuration`, and the wall clock is kept separately in `sessionDuration`, going only into telemetry.
- **`server_session_id`**: the session id delivered by the server's `opened`, a bridge for cross-end correlation of server logs (searchable by the `sessionId` field in production CloudWatch Logs / development Loki). The client only receives and persists it and never generates it; nil = the session never reached `opened` (failure before the handshake) or the record was written before this column existed. Manual retry overwrites: each retry builds a new WS session and gets a new sessionId, overwriting this field, so the record always reflects the server session that produced the current text. It is unrelated to and not reused with AgentMonitoring's `SessionID` (agent session identity).
- **`variant` / `second_pass`**: `second_pass` is the second-pass recognition conclusion (whole session), from the `secondPass` of the final frame — the single source of the vocabulary is the server `internal/metrics`: `used` / `missed` / `engine_error` / `short_bypass` (recording shorter than 2.5s, settled when the first-pass draft arrives, without waiting for the race window). The second pass is always dual-engine. Values outside the vocabulary (e.g. `solo` in rows written by earlier builds) are shown faithfully as is. nil = the second pass was not triggered (no `context.asr` sent / word extraction failed, timed out or empty result / the server has no second pass configured). It is a client-side field for statistics on second-pass trigger frequency and conclusion distribution, and the server leaves a trace of the same scope via `ws:secondpass_final`. Manual retry overwrites: `second_pass` is overwritten by the result of the retry session's final frame (attribution scope does not drift; a failed retry keeps the original value). `variant` is a leftover A/B-experiment column: new records are always nil; rows carrying `"v1"` / `"v2"` are read as is and kept unchanged on retry.
- **Audio directory**: `~/Library/Application Support/SlashVibe/DictationRecords/`, file name `dictation-<uuid>.wav`, with PCM exactly identical to the bytes sent to ASR (s16le / mono / session sample rate).
- **Record cap** (`DictationRecordLimit.maxRecords`, `#if DEBUG` 1000 / release 100): eviction on the write side. `append` inserts first, then looks up rows falling outside the window and deletes them, and finally deletes their audio files in pairs (this actor is the only writer of the table, so sequence equals consistency; crash leftovers are evicted again by the next append, and after a DEBUG database is switched back to a release build the excess rows are likewise converged by the next append, with no migration needed).
- **Schema evolution**: goes through `AppDatabaseMigrator` (PRAGMA user_version, append-only, one transaction per migration). A new migration version must be greater than the `user_version` an existing database may hold (databases from before the v1 baseline hold ≤ 6). Migration v7 added `interrupted` (`INTEGER NOT NULL DEFAULT 0`, 1 = recognition-interrupted marker; a retry transition sets it to 0 via UPDATE).

## Capture chain

```
begin: after startCapture succeeds → audioRecorder.startRecording(sampleRate:)
pumpAudio: each chunk → audioSession.append(chunk.data) (non-blocking enqueue) → client.send
terminal states (VoiceSessionCompletion dequeues uniformly):
  delivered           → finish audio, record success
  failed (audio already on disk) → finish audio (kept), record failed-pending
  failed (WS_NO_SPEECH) → finish audio (kept), record empty recording (no_speech=1; replay is meaningless for transcription, no retry entry, playable for checking)
  failed (empty capture) → finish audio keeping only the header shell, record empty recording (audio pump started but 0 bytes throughout = input source missing, such as no headphones plugged in)
  failed (no audio)   → no record (permission/capture failure)
  discardedTooShort   → discard audio, record too-short discarded entry (no audio)
  discardedEmpty      → finish audio (kept), record empty recording (no_speech=1; server wrapped up normally but no text)
  cancelled           → discard audio, no record
```

- A recording write failure only invalidates the session and stops writing; it does not throw or affect ASR sending; `finish` returns nil for a junk clip.
- Terminal-state signal: `captureRunnerDidComplete(_ completion: VoiceSessionCompletion)`, with `kind` distinguishing all paths (the Screen's Other round is `deliveredToScreen` and does not enter local records); `completion.serverSessionID` carries the server session id the runner captured from the `opened` event (nil for failures before the handshake) and is persisted with the record. `VoiceSessionCoordinator` forwards everything to `DictationSessionRecorder.recordSession`, and whether to record and in what state is decided by the history coordinator. A persistence failure only leaves a log and does not affect the main dictation chain.

## Manual retry (failed pending → successfully transcribed)

- `DictationTranscriptionRetryEngine`: reads the PCM from `loadAudioPCM` → builds the request per `SpeechSessionRequestBuilder` (the same rules as the live chain, with the sample rate taken from the actual recording overriding the current setting) → starts a one-shot WS session → replays in chunks with rate limiting (3200B/25ms, injectable) → `finalize` → receives `final`/`polishDone`/`closed`. It **does not go through** the runner state machine (no PTT/overlay/target capture/paste semantics). The watchdog = caps `maxSession + finalizeSettle` timeout fallback. The retry session's `opened` sessionId is carried back via `VoiceTranscriptResult.serverSessionID`.
- Success: `store.updateRecord` transitions the record in place from failed-pending to successfully transcribed (keeping the original `createdAt` and audio) and overwrites `server_session_id` with the retry's new session id (the record always points to the server session that produced the current text); the UI copies the polished text (or the original if none) to the clipboard + toast.
- Still failing: stays failed-pending, `attempt_count + 1`, and `server_session_id` keeps its original value (the retry produced no new text), with a toast suggesting to try again later.
- The user-facing failure cause is uniformly "Transcription failed"; the breakdown (`DictationTranscriptionRetryError`) is kept only as diagnostic trace.

## UI

- The main window `NavItemID.records` ("Records"), localization keys `hostNav.records` (AppMain) and `records.*` (AppRecords table).
- Debug and Release share a **single-column timeline feed**: each record is one card, with the delivered text as the protagonist; the collapsed state is limited to 4 lines, and an inline "Expand full text" appears only when the full text is actually taller than 4 lines at the same width, re-measured when the window width changes. Each successfully delivered card shows exactly one polish status in the meta row: Polished (succeeded with changes) / Unchanged (succeeded but the text is the same) / Polish failed / Polish not enabled ("colored dot + text"). The original-text entry is always present on all successfully delivered cards: with changes it shows a left-border ASR quote, and in other states it says "The ASR original matches the delivered text". Copy and delete appear on hover, and playable records keep a play button always visible. The title row (title / count / search / clear) and the feed share a content width that scales with the main window and a uniform page margin; when space is insufficient the toolbar wraps below the title.
- Playback is an **in-card inline state**: the current record expands a waveform scrubber + time + close under the meta row, with the meta play button handling pause / resume; the page keeps no bottom dock or dedicated clearance. A lightweight defocus anchor (time + pause / resume + close) appears only after the playing card scrolls completely out of the feed viewport; clicking the time scrolls back to the current card, and the anchor disappears when the card is visible again or playback ends. The waveform is supplied cached per record by `DictationAudioWaveformSource` (`AVAudioFile` whole-file read with peak aggregation, via the `AVDictationAudioWaveformReader` adapter), and a read failure is presented as flat bars.
- Clear goes through `confirmationDialog` (destructive); delete is immediate + toast (playback is stopped only when deleting the record being played); retry success/failure toasts; failed record cards have an inline retry button. The empty-recording card (`emptyRecording`) has no retry and no playback, with a one-line muted copy guiding checking the microphone/headphones and dictating again (placeholder text "No speech detected" + orange-dot badge "Recording is empty").
- Playback goes through `DictationAudioPlaybackPort` (`AVAudioPlayer` adapter): play / pause, full stop and unload, and click or drag seek are three independent intents. After a drag starts, a local scrub preview drives the waveform and time, and after release that preview is held until the corresponding async seek has been committed; a late completion of an old seek must not clear a newer drag round, and the 100ms playback polling must not make the progress flash back. After a seek during playback it continues, and after a seek while paused it stays paused; natural end or seeking to the end unloads and clears the page playback, so the inline player and the defocus anchor disappear together. Deleting the record, clearing and leaving the page also stop playback completely; only during playback is the scoped playback refreshed at about a 100ms period, without resending the records snapshot.

## Tests

`Tests/SlashVibeLogicTests/SlashVibeTests/Records/`:

- `SQLiteDictationRecordStoreTests` — order / field round trip (including attempt_count, `server_session_id`, `audio_bytes` -1 → nil) / cap eviction (including paired audio deletion; tests run against the `maxRecords` constant, so a Debug build takes the 1000-record path) / single delete / clear / URL resolution / `updateRecord` transitions and audio retention (including sessionId overwrite) / `loadAudioPCM` WAV parsing and corruption fallback.
- `WAVDictationAudioRecorderTests` — WAV header fields / empty data nil / header shell retention and truncation of captured PCM (`retention: .headerShellOnly` contains only the header) / idempotent discard / independent concurrent sessions.
- `DictationHistoryCoordinatorTests` — four-state mapping (including empty-recording persistence and terminal states that are not recorded) / `serverSessionID` persistence / snapshot increments and cap trimming / in-place transition on retry success and polish folding / retry success overwrites sessionId, retry failure keeps the original sessionId / retry failure attempt count +1 / preconditions (engine missing, not pending, record does not exist, audio missing).
- `DictationTranscriptionRetryEngineTests` — success (polish / no-polish fallback, including `serverSessionID` capture and nil fallback) / empty text / fatal error / connection and network failure mapping / sample rate override and full chunked sending.
- `AppDatabaseMigratorTests` — full migration to the latest (including #4 variant/second_pass with old rows NULL, and #5 audio_bytes with old rows -1) / a v2 database runs only migration #3 adding `server_session_id` with old rows NULL / idempotent re-run.
- `DictationRunnerAudioBypassTests` — runner-level terminal states: delivery carries audio, too-short discards audio, failure keeps audio, empty capture keeps the placeholder shell and overrides the hint to the microphone check (a connection failure with the pump not started keeps the network copy), cancel / empty text / permission failure leave no trace.
- `RecordsFeedPresentationV8Tests` — the four-state polish projection of successful deliveries, and the always-present original-text two states of all delivered cards.
- `RecordsPageV8PlaybackTests` / `AVDictationAudioPlayerV8Tests` — meta play / pause, single in-card inline player switching, clearing on natural end and seek to end, scrub preview waiting for the matching seek and ignoring old completions, immediate replay after the adapter unloads.

## Source app and scene

`DictationRecord.sourceContext` is frozen at voice start and persisted to local SQLite with the terminal state (migration v7), and a retry keeps the original source. Records without a source show unknown; no URL / screen body text is stored, and no upload or authentication is added. For the contract and icon strategy see [Source app and scene](dictation-source-context.md).
