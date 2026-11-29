import Foundation
import SlashVibeDomain

/// Unified outbound payload for a session's terminal state (the only parameter of `captureRunnerDidComplete`).
/// Consumers: usage stats, diagnostics, local dictation records (docs/modules/VoiceInput/voice-session-state.md "failure retrieval seam").
/// `kind` distinguishes all terminal paths; `audio` is the recording side-channel artifact (non-nil only for delivered and "failed with audio saved to disk").
public struct VoiceSessionCompletion: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// User cancelled (overlay x / button 2): not the result of a transcription attempt, no record is written.
        case cancelled
        /// Duration too short, discarded.
        case discardedTooShort
        /// No speech detected: header-only audio is stored as an "empty recording" record; if audio is nil (side channel not enabled / write failed), no record is written.
        case discardedEmpty
        /// Delivered successfully.
        case delivered(result: VoiceTranscriptResult, outcome: TranscriptDeliveryOutcome)
        /// Fill back the Screen's Other row: no paste, no polish, and no history or usage written.
        case deliveredToScreen(result: VoiceTranscriptResult)
        /// Transcription failed (whether audio is kept is distinguished by whether audio is nil; nil = the failure happened before audio was saved to disk, no record is written).
        case failed(failure: SpeechFailure)
        /// Recognition interrupted: the user stopped after the server closed was marked while recording -- no text is pasted; the first-half text and
        /// the full recording are archived and can be retried. `partial` = final text accumulated before the interruption (nil = no final yet).
        case recognitionInterrupted(partial: VoiceTranscriptResult?)
    }

    public let kind: Kind
    public let startedAt: Date
    /// Settlement wall clock: from startedAt to the settlement moment, including handshake and wrap-up waits. Telemetry only; not part of the delivery decision.
    public let sessionDuration: TimeInterval
    /// Recording duration: capture actually started -> stop intent. Used for the delivery decision and record display; nil = capture never started.
    public let recordingDuration: TimeInterval?
    public let audio: DictationAudioFile?
    /// Measured duration of the audio saved to disk (converted from PCM bytes, same source as record-page playback); nil = no audio or header-only.
    public let audioDuration: TimeInterval?
    /// Session id sent down by the server's opened message; the bridge for correlating server logs across ends.
    /// nil = the session never reached opened (failed before the handshake). The client never generates it.
    public let serverSessionID: String?
    /// The protocol no longer has variant semantics; always nil (kept for persistence schema compatibility, no new values written).
    public let variant: String?
    /// Second-pass conclusion (whole-session semantics): used/missed/engine_error/short_bypass, from the final frame;
    /// nil = second pass not triggered (context.asr not sent / vendor has no text surface / server not enabled).
    /// Goes into the dictation record for trigger frequency and conclusion distribution statistics.
    public let secondPass: String?
    public let sourceContext: DictationSourceContext?

    public init(
        kind: Kind,
        startedAt: Date,
        sessionDuration: TimeInterval,
        recordingDuration: TimeInterval? = nil,
        audio: DictationAudioFile?,
        audioDuration: TimeInterval? = nil,
        serverSessionID: String? = nil,
        variant: String? = nil,
        secondPass: String? = nil,
        sourceContext: DictationSourceContext? = nil
    ) {
        self.kind = kind
        self.startedAt = startedAt
        self.sessionDuration = sessionDuration
        self.recordingDuration = recordingDuration
        self.audio = audio
        self.audioDuration = audioDuration
        self.serverSessionID = serverSessionID
        self.variant = variant
        self.secondPass = secondPass
        self.sourceContext = sourceContext
    }

    // MARK: - Convenience accessors (stats / records / test assertions)

    /// Duration for record display and writing: measured audio first (same source as playback), then recording duration, finally falls back to the settlement wall clock.
    /// The single source of truth for this scope; consumers should not each assemble their own `??`.
    public var recordDuration: TimeInterval {
        audioDuration ?? recordingDuration ?? sessionDuration
    }

    public var result: VoiceTranscriptResult? {
        switch kind {
        case .delivered(let result, _): return result
        case .deliveredToScreen(let result): return result
        default: return nil
        }
    }

    public var outcome: TranscriptDeliveryOutcome? {
        if case .delivered(_, let outcome) = kind { return outcome }
        return nil
    }

    public var failure: SpeechFailure? {
        if case .failed(let failure) = kind { return failure }
        return nil
    }
}
