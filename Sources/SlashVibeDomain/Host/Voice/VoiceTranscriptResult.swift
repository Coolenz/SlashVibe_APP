import Foundation

/// Text result of one recording session (produced by the state machine after closed, `VoiceCaptureSession.result`).
public struct VoiceTranscriptResult: Sendable, Equatable {
    public let original: String   // ASR original text (final.text); kept as a trace for "failure retrieval / transcription records"
    public let polished: String   // text to paste (the publish input); == original when not polished/degraded
    /// polish execution state (server polishDone.changed kept as is):
    /// nil = polishDone not received (not requested / backend not enabled); false = executed but text unchanged (result unchanged or degraded); true = executed with changes.
    public let polishChanged: Bool?
    /// Polish execution status (server polishDone.status kept as is):
    /// nil = polishDone not received; failed = polish failed and degraded to the original text (explicitly distinct from "succeeded but unchanged").
    public let polishStatus: VoicePolishStatus?
    /// Server session id that produced this result (delivered by opened). Captured and carried back when the retry engine builds its own session,
    /// for DictationHistoryCoordinator.retryRecord to overwrite the record's serverSessionID.
    /// The normal dictation path carries it at the top level of VoiceSessionCompletion, so this field is always nil.
    public let serverSessionID: String?
    /// The protocol no longer has variant semantics, so always nil (the persisted field is kept).
    public let variant: String?
    /// Second-pass conclusion (whole-session semantics): used/missed/engine_error, captured from the final frame and carried back by the retry engine;
    /// the normal dictation path carries it at the top level of Completion, so always nil.
    public let secondPass: String?

    public init(
        original: String,
        polished: String,
        polishChanged: Bool? = nil,
        polishStatus: VoicePolishStatus? = nil,
        serverSessionID: String? = nil,
        variant: String? = nil,
        secondPass: String? = nil
    ) {
        self.original = original
        self.polished = polished
        self.polishChanged = polishChanged
        self.polishStatus = polishStatus
        self.serverSessionID = serverSessionID
        self.variant = variant
        self.secondPass = secondPass
    }
}
