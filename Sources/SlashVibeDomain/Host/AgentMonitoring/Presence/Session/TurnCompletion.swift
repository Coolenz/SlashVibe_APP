import Foundation

/// The final fact of a turn that has terminated.
public struct TurnCompletion: Sendable, Equatable {
    /// Final text explicitly provided by the terminal observation; when missing, Presentation chooses the fallback content.
    public let text: String?

    /// The time at which the terminal observation accepted by Application occurred.
    public let endedAt: Date

    public init(
        text: String? = nil,
        endedAt: Date
    ) {
        precondition(
            text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "completion text must be nil or contain visible text"
        )
        self.text = text
        self.endedAt = endedAt
    }
}
