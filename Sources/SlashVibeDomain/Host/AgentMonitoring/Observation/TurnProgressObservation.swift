import Foundation

/// Progress text for the current turn, provided by the source and explicitly output by the agent.
///
/// Infrastructure handles parsing, redaction and length limits, but does not compose text
/// from tool activity, nor generate a summary on the agent's behalf.
public struct TurnProgressObservation: Sendable, Equatable, Codable {
    public let text: String

    public init(text: String) {
        precondition(
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "turn progress text must contain visible text"
        )
        self.text = text
    }
}
