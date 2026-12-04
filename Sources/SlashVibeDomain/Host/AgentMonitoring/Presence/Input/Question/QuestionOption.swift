/// One selectable option in a single-choice or multiple-choice question.
public struct QuestionOption: Sendable, Equatable {
    public let id: QuestionOptionID
    public let label: String
    public let description: String?

    /// Whether the user may still provide custom text after selecting this option, e.g. “Other”.
    public let allowsFreeform: Bool

    public init(
        id: QuestionOptionID,
        label: String,
        description: String? = nil,
        allowsFreeform: Bool = false
    ) {
        precondition(!label.isEmpty, "option label must not be empty")
        precondition(description?.isEmpty != true, "description must be nil or non-empty")
        self.id = id
        self.label = label
        self.description = description
        self.allowsFreeform = allowsFreeform
    }
}
