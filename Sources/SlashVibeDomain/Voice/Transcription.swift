import Foundation

/// Explicit result of text delivery; copiedToClipboard may be returned only when the text was actually written to the clipboard.
public enum TranscriptDeliveryOutcome: Sendable, Equatable {
    case pasted              // Cmd+V paste succeeded
    case copiedToClipboard   // no permission / paste failed, fell back to the clipboard
    case clipboardWriteFailed
}

/// Text delivery boundary: puts the polished result into the user's target (the focused input box, with the clipboard as fallback).
public protocol TranscriptPublishPort: Sendable {
    func publish(_ text: String) async -> TranscriptDeliveryOutcome
}

/// Captures the focus target on key down and clears it on teardown (AX focus capture of path 2).
public protocol TranscriptTargetCapturePort: Sendable {
    func captureCurrentTarget() async
    func clearCapturedTarget() async
}
