/// Stable identity of an option within a single question.
///
/// optionKey only needs to be stable and unique within its owning question:
/// - when the product provides a stable option ID, the native value is used;
/// - otherwise the option label is used directly as the key — the provider's own
///   tool_response.answers also uses the label as the value, so the content is the identity.
public struct QuestionOptionID: Hashable, Sendable {
    public let questionID: QuestionID
    public let optionKey: String

    public init(
        questionID: QuestionID,
        optionKey: String
    ) {
        precondition(!optionKey.isEmpty, "optionKey must not be empty")
        self.questionID = questionID
        self.optionKey = optionKey
    }
}
