import Foundation

/// Recording session failure classification (aligned with the product's "user-visible exception paths").
/// Represents only failures that "terminate the session"; hints with fatal=false (such as WS_AUDIO_IDLE) are not failures and go through the event layer.
/// The "3-tier handling" (silent / needs user / generic) is the Application layer's policy for mapping this enum to actions, and is not expressed here.
public enum SpeechFailure: Sendable, Equatable {
    case networkUnavailable                       // network unavailable → "check network"
    case loginRequired                            // no local login credentials (class A preflight, decided on keyDown) → "please sign in first"
    case connectionFailed                         // connection failed → "retry / see instructions"
    case permissionDenied                         // microphone permission missing → "grant permission" (preparing phase)
    case server(code: String, message: String)    // server business error → mapped by code (i18n key + English log)
    /// finalizing phase never receives the server wrap-up (final/polishDone lost) → "recognition timeout" copy,
    /// but the diagnostic surfaces (log / debug snapshot) keep it distinct from internalError — it is the typical symptom of "polish presumably lost".
    case finalizeTimeout
    case internalError                            // client internal failure (decode, etc.) → generic fallback

    /// The server judged no speech detected (WS_NO_SPEECH): the failure attribution for an empty recording.
    public var isNoSpeechVerdict: Bool {
        if case .server(let code, _) = self, code == "WS_NO_SPEECH" { return true }
        return false
    }
}
