import Foundation

/// Optional final text provided when the source explicitly reports that a turn has completed or failed.
///
/// completed / failed is expressed by the case of TurnObservation; this value carries only the content common to both.
public struct TurnCompletionObservation: Sendable, Equatable, Codable {
    public let text: String?

    public init(text: String? = nil) {
        precondition(
            text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "completion text must be nil or contain visible text"
        )
        self.text = text
    }
}
