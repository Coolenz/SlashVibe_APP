# Dictation records

Local dictation records are both the dictation history and a log the user can look back through: each dictation stores one record in one of five states, with the recording's duration, the original text, the polished text and the audio. The data stays on this Mac only (SQLite plus audio files) and is not uploaded. Only the most recent N records are kept (100 in release, 1000 in DEBUG builds); audio is the bulk of disk usage.

There is no separate diagnostic store on this machine. To investigate across ends, use the `server_session_id` of a record to find the server logs.

## Five states

| State | Stored shape | Audio | What the user can do |
|---|---|---|---|
| Recording too short, discarded (`discardedTooShort`) | No text, no audio | Discarded | See the record and know "that attempt did not go through" |
| Transcription failed, pending (`failedPendingRetry`) | No text, has audio | Kept | Play back, retry manually |
| Empty recording (`emptyRecording`) | `no_speech=1`, or audio is only the file header (`audio_bytes` ≤ 44) | Kept; a 0-byte capture keeps only the header | Play back when full audio exists; no retry entry, and a one-line hint suggests checking the microphone |
| Recognition interrupted (`recognitionInterrupted`) | `interrupted=1`, may carry the partial text from before the interruption | Kept, including what was said after the interruption | Play back, retry manually |
| Transcribed (`delivered`) | Has text | Kept | Take, copy or play back at any time |

- **Recognition interrupted** comes from the stop settlement after the server's `closed` arrives during recording; see [capture-settlement](capture-settlement.md#settlement-rules). The partial text is not final: a successful retry overwrites it with the full text.
- **Empty recording** covers three kinds of "no usable speech": empty capture (input source missing, only the header), a server `WS_NO_SPEECH` (there was data but no speech was recognized), and `discardedEmpty` (the server wrapped up normally with empty text). The latter two keep the full audio.
- **A polish failure that falls back to delivering the original text counts as transcribed.** There is no intermediate state.

**Terminal states that are not recorded** (the overlay's immediate prompt is enough):

- The user cancels (the overlay's ×, or KEY3 under the default keymap).
- No speech detected, but the audio file was not written (the recording side-channel was off or the write failed).
- A failure before any audio reached the disk (permission denied, capture start failed).

The state is not stored in its own column; it is derived from the content: text present and not interrupted is transcribed; no audio is too short; `no_speech=1` or audio no larger than the header is empty recording, which takes precedence over the interrupt marker; `interrupted=1` is recognition interrupted; anything else is transcription failed. An old record without `audio_bytes` is treated as having audio. `attempt_count` is the number of retries. A successful retry resets `interrupted` to 0; a failed retry keeps the record's state.

## Data and storage

| Layer | Location | Responsibility |
|---|---|---|
| Domain | `Sources/SlashVibeDomain/Host/Records/` | `DictationRecord` and its status derivation, the `DictationRecordStore` protocol, the recording and playback protocols, the record cap |
| Infrastructure | `Sources/SlashVibeInfrastructure/Records/` | `SQLiteDictationRecordStore` (table, paired audio cleanup, `updateRecord`, WAV parsing), `WAVDictationAudioRecorder`, `AVDictationAudioPlayer` |
| Application | `Sources/SlashVibeApplication/Records/` | `DictationHistoryCoordinator` (terminal-state-to-record mapping, manual retry), `DictationTranscriptionRetryEngine` |
| App | `Sources/SlashVibeApp/Features/Records/` | The Records page |

- **Table**: `dictation_records`; the statements are in `AppDatabaseSchema+Records.swift`. Nullable columns are written as empty strings and normalized to nil on read.
- **`duration`**: the measured audio duration when audio exists (the same source as playback); otherwise the recording duration (capture start to stop); otherwise the settlement wall clock. The priority is decided in one place, `VoiceSessionCompletion.recordDuration`.
- **`server_session_id`**: the session id delivered by the server's `opened`; the client only receives and stores it, never generates it. nil means the session never reached `opened`. A manual retry overwrites it, so the record always points to the server session that produced the current text. It is unrelated to AgentMonitoring's session ids.
- **`second_pass`**: the second-pass conclusion delivered in the server's `final` frame, stored as is; nil means the second pass was not triggered. A manual retry overwrites it with the retry session's result; a failed retry keeps the original value.
- **`variant`**: a column left over from an old experiment; new records are always nil, old rows with a value are read as is and keep it across a retry.
- **Audio**: `~/Library/Application Support/SlashVibe/DictationRecords/dictation-<uuid>.wav`; the PCM is exactly the bytes sent to the recognition engine (s16le, mono, the session's sample rate).
- **Record cap** (`DictationRecordLimit.maxRecords`): eviction on write. `append` inserts first, then deletes the rows beyond the cap, then deletes their audio files. This actor is the only writer of the table; rows left over from switching between builds are converged by the next `append`, with no migration.
- **Migrations**: through `AppDatabaseMigrator` (`PRAGMA user_version`, append-only, one transaction per migration). v7 added the `interrupted` column.

## How a recording becomes a record

```
begin:                    after capture starts → audioRecorder.startRecording(sampleRate:)
pumpAudio:                each block → audioSession.append (non-blocking enqueue) → client.send
terminal states (VoiceSessionCompletion):
  delivered               → finish audio, record transcribed
  failed (has audio)      → keep audio, record failed pending retry
  failed (WS_NO_SPEECH)   → keep audio, record empty recording (no_speech=1)
  failed (empty capture)  → keep only the header, record empty recording
  failed (no audio)       → no record
  recognitionInterrupted  → keep the full audio, record recognition interrupted
  discardedTooShort       → discard audio, record too short
  discardedEmpty          → keep audio, record empty recording (no_speech=1)
  cancelled               → discard audio, no record
  deliveredToScreen       → no record
```

A failed audio write only invalidates that file and stops writing; it does not throw and does not affect what is sent to the recognition engine, and `finish` returns nil for the invalid file. Whether a terminal state is recorded, and with which state, is decided by `DictationHistoryCoordinator.recordSession`; a persistence failure only leaves a log and does not affect the dictation chain.

## Manual retry

Retry is offered for failed-pending and recognition-interrupted records whose audio is playable.

- `DictationTranscriptionRetryEngine` reads the PCM, builds the request with `SpeechSessionRequestBuilder` (the sample rate is the recording's actual value), starts a one-shot recognition session, replays at a limited rate (3200 bytes every 25 ms), sends `finalize` and waits for `final` / `polishDone` / `closed`. It does not go through the runner's state machine: there are no keys, overlay, target capture or paste. The watchdog is caps `maxSession + finalizeSettle`.
- Success: `updateRecord` turns the record into transcribed in place, keeps `createdAt` and the audio, overwrites `server_session_id` and resets `interrupted`; the page copies the text to the clipboard and shows a success toast.
- Failure: the record keeps its state (failed-pending or recognition interrupted), `attempt_count + 1`, `server_session_id` unchanged; the page suggests trying again later.

## Records page

The Records page in the main window is a single-column, paginated timeline with search and four filters (source, status, date, sort).

- One card per record, with the delivered text as the main content; the status badge appears only on cards that are not transcribed.
- Playback expands inside the card: play, pause, drag the position. An empty recording with only the header has no playback.
- Failed-pending and recognition-interrupted cards with playable audio have a retry entry; empty-recording cards have none and suggest checking the microphone.
- Cards offer copy and delete; deleting a record that is playing stops playback.
- The source label is described in [dictation-source-context](dictation-source-context.md).

## Related

- Depends on: [[adr/0006-dictation-capture-line-and-settlement]]
- Related: [[modules/VoiceInput/capture-settlement]]
- Related: [[modules/VoiceInput/voice-session-state]]
- Related: [[modules/VoiceInput/dictation-source-context]]
- Implemented by: `Sources/SlashVibeApplication/Records/`, `Sources/SlashVibeInfrastructure/Records/`, `Sources/SlashVibeDomain/Host/Records/`
- Tests: `Tests/SlashVibeLogicTests/App/Records/`, `Tests/SlashVibeLogicTests/App/Storage/AppDatabaseMigratorTests.swift`, `Tests/SlashVibeTests/Records/`
