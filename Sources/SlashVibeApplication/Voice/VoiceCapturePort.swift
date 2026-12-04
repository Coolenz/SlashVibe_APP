import Combine
import Foundation
import SlashVibeDomain

/// Where the text of one recording is delivered.
public enum VoiceCaptureDelivery: Sendable, Equatable {
    /// Paste or write into the currently focused input box, and count usage and records as ordinary dictation.
    case focusedInput
    /// Return to the Screen's Other row: no paste is published, no polish requested, and no history or usage written.
    case screenOther
}

/// Reserves recording ownership for device debugging; the recording still uses ordinary dictation's context, paste and completion status.
/// The session ID only authorizes the corresponding caller to control its own recording; an expired ID does not affect later recordings.
@MainActor
public protocol VoiceCapturePort: AnyObject {
    var completionPublisher: AnyPublisher<VoiceSessionCompletion, Never> { get }
    func beginCapture(
        source: PhysicalControlSourceKind,
        delivery: VoiceCaptureDelivery,
        completion: @escaping @MainActor (VoiceSessionCompletion) -> Void
    ) throws(VoiceCaptureStartError) -> UUID
    func repeatCapturePress(id: UUID)
    func releaseCapture(id: UUID)
    func endCapture(id: UUID)
    func cancelCapture(id: UUID)
    func interruptCapture(id: UUID)
}

public enum VoiceCaptureStartError: Error, Sendable, Equatable {
    case inactive
    case busy
}
