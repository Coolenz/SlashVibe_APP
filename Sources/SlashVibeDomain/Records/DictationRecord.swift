import Foundation

/// Local dictation record limit: keep only the most recent N records.
/// When the limit is exceeded, the write side evicts the oldest records (together with their audio files); the read side only ever sees the most recent N.
/// DEBUG internal builds raise it to 1000 (a day of heavy use exceeds 100 records, so this keeps the sample size);
/// once the cap is reached, the records page reminds the user to export feedback; release stays at 100 (audio is the bulk of disk usage).
/// Excess rows after switching between builds converge through write-side eviction on the next append; no migration is needed.
public enum DictationRecordLimit {
    #if DEBUG
    public static let maxRecords = 1000
    #else
    public static let maxRecords = 100
    #endif
}

/// Record status (five user-visible states; cancelled / no speech detected / no-audio failures are not recorded).
public enum DictationRecordStatus: String, Sendable, Equatable {
    /// Recording too short and discarded: no text, no audio, only a log entry, so the user knows "that attempt did not go through".
    case discardedTooShort
    /// Transcription failed and pending: audio is kept and the user can retry manually.
    case failedPendingRetry
    /// Empty recording (a variant of failed-pending): no speech detected (WS_NO_SPEECH verdict / normal finish with empty text), or zero bytes captured throughout
    /// (input source missing, e.g. no headset plugged in; the audio is only a placeholder shell). Not retryable (replay is guaranteed to be silent);
    /// when complete audio exists, it can be played back to check "whether nothing was actually said".
    case emptyRecording
    /// Recognition interrupted: the server closed while recording (uplink stalled / upstream dropped) and was marked, then settlement stopped --
    /// no text is pasted; the first-half text and the full recording are archived and can be retried (capture-settlement.md, "Settlement rules").
    case recognitionInterrupted
    /// Successful transcription: has valid text (a polish failure that falls back to delivering the original text also lands here; the internal fallback is invisible).
    case delivered
}

/// Local record of one dictation session.
public struct DictationRecord: Identifiable, Sendable, Equatable {
    public let id: UUID
    /// Session start time (start of the recording span; end = createdAt + duration).
    public let createdAt: Date
    /// Record display duration (seconds): the measured audio duration when audio is saved to disk (same source as playback); otherwise the recording duration
    /// (capture start -> stop intent); if neither exists, falls back to the settlement wall clock.
    public let duration: TimeInterval
    /// Raw ASR transcript text; an empty string for too-short and failed states.
    public let rawText: String
    /// Polished text; nil = no valid polish was produced (polish not enabled, or the polish result equals the original).
    public let polishedText: String?
    /// Audio file name (relative to the dictation audio directory); nil = no audio kept (too-short discard and no-audio paths).
    public let audioFileName: String?
    /// Audio file size in bytes (including the WAV header); nil = unknown (old record, decoded from the column default -1).
    /// <= `DictationAudioFile.wavHeaderByteCount` means an empty-recording placeholder shell (input source missing), used to derive the empty-recording state.
    public let audioBytes: Int?
    /// Number of manual retries already run (0 = not retried yet).
    public let attemptCount: Int
    /// Polish execution status (a fact dimension independent of `polishedText`):
    /// nil = polish was not run in this session (not requested / backend not enabled);
    /// false = ran but produced no changed text (result unchanged or fallback -- `polishedText` is nil, delivery is the original text);
    /// true = ran and changed the text (`polishedText` is non-nil).
    public let polishChanged: Bool?
    /// Polish execution status (server polishDone.status kept as is):
    /// nil = polish not run; failed = polish failed and fell back to the original text (clearly distinguished from "succeeded with no change").
    public let polishStatus: VoicePolishStatus?
    /// Session id sent down by the server's opened message; the bridge for correlating server logs across ends.
    /// nil = the session never reached opened (failed before the handshake). The client never generates it.
    /// Retry overwrite: each manual retry creates a new WS session and gets a new sessionId, which overwrites this field.
    public let serverSessionID: String?
    /// No-speech-detected marker (server WS_NO_SPEECH verdict, or normal finish with empty text):
    /// the basis for the "empty recording" state. The difference from `failedPendingRetry` is that replay is guaranteed to be silent --
    /// there is no retry entry, but the audio is fully kept and can be played back to check "whether nothing was actually said".
    public let noSpeech: Bool
    /// Recognition-interrupted marker: this session was settled before reaching a completion boundary due to a bad connection message. An interrupted record may carry non-empty
    /// first-half text (rawText); it cannot be derived from rawText and must be persisted in its own column; a successful retry resets it and a failed retry keeps it.
    public let interrupted: Bool
    /// The protocol no longer has variant semantics; new records are always nil (old records are still read, and Insights groups them by history).
    public let variant: String?
    /// Second-pass conclusion (whole-session semantics): used/missed/engine_error; nil = second pass not triggered.
    /// Client-side field for second-pass trigger frequency and conclusion distribution statistics (the server leaves the same-scope trace via ws:secondpass_final).
    public let secondPass: String?
    /// nil = historical record, or the source was not obtained when recording started; it is not backfilled from the current foreground app.
    public let sourceContext: DictationSourceContext?

    public init(
        id: UUID,
        createdAt: Date,
        duration: TimeInterval,
        rawText: String,
        polishedText: String?,
        audioFileName: String?,
        audioBytes: Int? = nil,
        attemptCount: Int = 0,
        polishChanged: Bool? = nil,
        polishStatus: VoicePolishStatus? = nil,
        serverSessionID: String? = nil,
        noSpeech: Bool = false,
        interrupted: Bool = false,
        variant: String? = nil,
        secondPass: String? = nil,
        sourceContext: DictationSourceContext? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.duration = duration
        self.rawText = rawText
        self.polishedText = polishedText
        self.audioFileName = audioFileName
        self.audioBytes = audioBytes
        self.attemptCount = attemptCount
        self.polishChanged = polishChanged
        self.polishStatus = polishStatus
        self.serverSessionID = serverSessionID
        self.noSpeech = noSpeech
        self.interrupted = interrupted
        self.variant = variant
        self.secondPass = secondPass
        self.sourceContext = sourceContext
    }

    public var status: DictationRecordStatus {
        // status is not stored in its own column: it is derived from the record content (delivered = has text and not interrupted;
        // interrupted = interrupt marker + playable audio; emptyRecording = no-speech marker or
        // empty-shell audio (<= WAV header, input source missing / replay silent and invalid; takes precedence over the interrupt marker);
        // failed = has audio but no text; tooShort = neither).
        // The five states are decided on the write side by DictationHistoryCoordinator; this derivation maps one-to-one to what is written.
        if !rawText.isEmpty, !interrupted { return .delivered }
        guard audioFileName != nil else { return .discardedTooShort }
        if noSpeech { return .emptyRecording }
        if let audioBytes, audioBytes <= DictationAudioFile.wavHeaderByteCount { return .emptyRecording }
        if interrupted { return .recognitionInterrupted }
        return .failedPendingRetry
    }

    /// Whether the audio is actually playable: a header-only placeholder (<= WAV header, 0 bytes captured) has no PCM to play;
    /// old records with unknown byte count are treated as playable (consistent with the derived state).
    public var hasPlayableAudio: Bool {
        guard audioFileName != nil else { return false }
        guard let audioBytes else { return true }
        return audioBytes > DictationAudioFile.wavHeaderByteCount
    }
}

public enum DictationRecordError: Error, Sendable, Equatable {
    case recordNotFound
    case persistenceFailed
}

/// PCM payload of the record audio (WAV parse result).
public struct DictationAudioPCM: Sendable, Equatable {
    public let data: Data
    public let sampleRate: Int

    public init(data: Data, sampleRate: Int) {
        self.data = data
        self.sampleRate = sampleRate
    }
}

/// Local dictation record store. The implementation owns the paired lifecycle of the SQLite record table and audio files:
/// evicting / deleting a record must delete its audio file at the same time.
public protocol DictationRecordStore: Sendable {
    /// Append one record; when the limit is exceeded, evict the oldest records and delete their audio files.
    func append(_ record: DictationRecord) async throws
    /// Most recent records, sorted new -> old, at most `DictationRecordLimit.maxRecords`.
    func latestRecords() async throws -> [DictationRecord]
    /// Delete a single record and its audio file; throws `recordNotFound` if the record does not exist.
    func deleteRecord(id: UUID) async throws
    /// Delete all records and all audio files.
    func deleteAllRecords() async throws
    /// Absolute path of the audio file; returns nil if the file does not exist.
    func audioFileURL(forFileName fileName: String) async -> URL?
    /// Retry transition: updates text, polish execution status, attempt count and server session id (status is derived from content); the audio file is left untouched.
    /// `interrupted` is the marker's value after the transition, passed explicitly by the caller. A successful retry passes false: the retry session's outcome replaces the original one (delivered).
    /// A failed retry passes the record's current value: an interrupted record stays interrupted instead of being derived as delivered from its first-half text.
    /// `serverSessionID` = the server session id that produced this text (retry overwrite semantics); nil = the session never reached opened.
    /// `secondPass` is overwritten with the retry session's final frame result (attribution scope does not drift); `variant`
    /// is always nil for new requests; a retry keeps the original value.
    func updateRecord(
        id: UUID,
        rawText: String,
        polishedText: String?,
        attemptCount: Int,
        polishChanged: Bool?,
        polishStatus: VoicePolishStatus?,
        serverSessionID: String?,
        variant: String?,
        secondPass: String?,
        interrupted: Bool
    ) async throws -> DictationRecord
    /// Reads the record audio's PCM and sample rate (WAV header parse); returns nil if there is no audio or the file is missing / corrupt.
    func loadAudioPCM(for record: DictationRecord) async -> DictationAudioPCM?
}
