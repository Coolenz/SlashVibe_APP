/// The structured set of questions the user needs to complete a question request.
public struct QuestionPrompt: Sendable, Equatable {
    /// Context the Agent provides before the specific questions; nil when not provided.
    public let context: String?

    /// Ordered in the answer order the product requires; must contain at least one item.
    public let questions: [QuestionItem]

    public init(
        context: String? = nil,
        questions: [QuestionItem]
    ) {
        precondition(context?.isEmpty != true, "context must be nil or non-empty")
        precondition(!questions.isEmpty, "QuestionPrompt requires at least one question")
        precondition(
            Set(questions.map(\.id)).count == questions.count,
            "QuestionPrompt cannot contain duplicate question IDs"
        )
        self.context = context
        self.questions = questions
    }
}
