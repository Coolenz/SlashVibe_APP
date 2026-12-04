/// The answer modes a single question allows the user to use.
public enum QuestionAnswerMode: Sendable, Equatable {
    /// The user types arbitrary text directly.
    case freeText

    /// The user must choose one item from a non-empty option list.
    case singleChoice(options: [QuestionOption])

    /// The user may choose multiple items from a non-empty option list.
    case multipleChoice(options: [QuestionOption])
}
