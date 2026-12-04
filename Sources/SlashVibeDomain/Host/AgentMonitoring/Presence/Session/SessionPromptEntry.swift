import Foundation

/// A main-turn user prompt the Mac actually observed within one Agent session.
///
/// Screen consumes only its text projection; TurnID and time are used only for Mac-side deduplication and stable ordering.
public struct SessionPromptEntry: Sendable, Equatable {
    public let turnID: TurnID
    public let text: String
    public let occurredAt: Date

    public init(turnID: TurnID, text: String, occurredAt: Date) {
        precondition(
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "session prompt text must contain visible text"
        )
        self.turnID = turnID
        self.text = text
        self.occurredAt = occurredAt
    }
}
