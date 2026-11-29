/// Stable identity of a question within one question request.
///
/// questionKey is normalized by Observation:
/// - when the product provides a stable answer key, the native value is used;
/// - otherwise the question text is used directly as the key — the provider's own
///   tool_response.answers also keys by text, so the content is the identity,
///   and there is no need to invent an extra synthetic key.
/// - duplicate question text causes key collisions, which aligns with the provider's own capability
///   (the uniqueness of the keys in the provider's answers JSON object cannot express duplicate text).
public struct QuestionID: Hashable, Sendable {
    public let requestID: UserInputID
    public let questionKey: String

    public init(
        requestID: UserInputID,
        questionKey: String
    ) {
        precondition(requestID.kind == .question, "QuestionID requires a question UserInputID")
        precondition(!questionKey.isEmpty, "questionKey must not be empty")
        self.requestID = requestID
        self.questionKey = questionKey
    }
}
