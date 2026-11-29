/// A single question in a question request that the user needs to answer.
public struct QuestionItem: Sendable, Equatable {
    public let id: QuestionID

    /// A short label in a multi-question form, e.g. “Framework”; nil when not provided.
    public let header: String?

    /// The full question text shown to the user.
    public let text: String

    /// How the user is allowed to answer.
    public let answerMode: QuestionAnswerMode

    public init(
        id: QuestionID,
        header: String? = nil,
        text: String,
        answerMode: QuestionAnswerMode
    ) {
        precondition(header?.isEmpty != true, "header must be nil or non-empty")
        precondition(!text.isEmpty, "question text must not be empty")
        switch answerMode {
        case .freeText:
            break

        case .singleChoice(let options), .multipleChoice(let options):
            precondition(!options.isEmpty, "choice questions require at least one option")
            precondition(
                Set(options.map(\.id)).count == options.count,
                "choice questions cannot contain duplicate option IDs"
            )
            precondition(
                options.allSatisfy { $0.id.questionID == id },
                "every option must belong to this question"
            )
            precondition(
                options.filter(\.allowsFreeform).count <= 1,
                "a question can contain at most one freeform option"
            )
        }
        self.id = id
        self.header = header
        self.text = text
        self.answerMode = answerMode
    }
}
