import Foundation

/// Session identity of the screen page, kept for hardware debugging and idle key routing; it does not decide delivery of the recording text.
public enum VoiceTarget: Sendable, Equatable {
    case focusedInput
    case codexConversation(id: String)
    case unresolvedDetail
}
