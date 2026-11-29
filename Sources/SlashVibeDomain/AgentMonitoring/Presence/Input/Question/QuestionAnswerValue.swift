/// The answer value the user submits for a single question.
///
/// This type expresses the answer shape; whether it matches a specific QuestionItem
/// is validated uniformly when QuestionAnswer is constructed.
public enum QuestionAnswerValue: Sendable, Equatable {
    /// Text submitted for a freeText question.
    case text(String)

    /// Select one item for a singleChoice question.
    /// When an allowsFreeform option is selected, freeformText carries the custom content.
    case singleChoice(
        optionID: QuestionOptionID,
        freeformText: String?
    )

    /// Select one or more items for a multipleChoice question; the option set has no ordering semantics.
    case multipleChoice(
        optionIDs: Set<QuestionOptionID>,
        freeformText: String?
    )
}
