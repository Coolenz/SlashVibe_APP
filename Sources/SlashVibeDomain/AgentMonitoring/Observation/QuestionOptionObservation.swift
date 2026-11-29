import Foundation

/// A single choice provided by the source, not yet bound to a canonical QuestionOptionID.
public struct QuestionOptionObservation: Sendable, Equatable, Codable {
    public let optionKey: String
    public let label: String
    public let description: String?
    public let allowsFreeform: Bool

    public init(
        optionKey: String,
        label: String,
        description: String? = nil,
        allowsFreeform: Bool = false
    ) {
        precondition(!optionKey.isEmpty, "optionKey must not be empty")
        precondition(
            !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "option label must contain visible text"
        )
        precondition(
            description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "description must be nil or contain visible text"
        )

        self.optionKey = optionKey
        self.label = label
        self.description = description
        self.allowsFreeform = allowsFreeform
    }
}
