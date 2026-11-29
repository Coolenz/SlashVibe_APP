import Foundation

/// The Agent's latest user-visible narration of the overall progress of the current turn.
///
/// Observation provides normalized, redacted agent-authored text;
/// Application updates this value only after completing turn association, out-of-order handling and source-priority judgment.
public struct TurnProgress: Sendable, Equatable {
    public let text: String
    public let occurredAt: Date

    public init(
        text: String,
        occurredAt: Date
    ) {
        precondition(
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "turn progress text must contain visible text"
        )
        self.text = text
        self.occurredAt = occurredAt
    }
}
