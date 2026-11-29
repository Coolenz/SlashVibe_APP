/// Description of the Codex IPC question writeback channel held by the `AgentWritebackCoordinator` routing source of truth.
///
/// Synthesized by Application at registration from "IPC snapshot pending request + current Presence question":
/// `requestID` comes from the snapshot (the writeback handle), and `optionLabelsByKey` comes from the Presence question
/// (the submission carries only optionKey, while the answer payload needs the label).
/// With the current rollout parsing, optionKey == label and the mapping is the identity; if rollout options later carry
/// a native id, this mapping still guarantees the label is written out.
public struct CodexIPCQuestionRoute: Sendable, Equatable {

    public struct Question: Sendable, Equatable {
        /// codex question id == SlashVibe questionKey.
        public let questionKey: String

        /// Submission-side optionKey → the option label required by the IPC answer payload.
        public let optionLabelsByKey: [String: String]

        public init(questionKey: String, optionLabelsByKey: [String: String]) {
            self.questionKey = questionKey
            self.optionLabelsByKey = optionLabelsByKey
        }
    }

    public let conversationID: String
    public let requestID: CodexIPCRequestID
    public let questions: [Question]

    public init(
        conversationID: String,
        requestID: CodexIPCRequestID,
        questions: [Question]
    ) {
        self.conversationID = conversationID
        self.requestID = requestID
        self.questions = questions
    }

    /// Translates the submission's optionKey into the answer payload's label.
    /// When there is no mapping, falls back to the optionKey itself (the two are identical under the current protocol).
    public func answerLabel(optionKey: String, questionKey: String) -> String {
        guard let question = questions.first(where: { $0.questionKey == questionKey }) else {
            return optionKey
        }
        return question.optionLabelsByKey[optionKey] ?? optionKey
    }
}
