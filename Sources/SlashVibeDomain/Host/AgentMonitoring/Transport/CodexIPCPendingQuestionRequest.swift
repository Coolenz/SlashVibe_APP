/// A pending question request found in one follow snapshot (IPC-side source of truth).
///
/// `requestID` is the JSON-RPC id used for writeback; the rollout persistent record does not have this id,
/// and it is the only incremental information the IPC snapshot has over the rollout observation.
public struct CodexIPCPendingQuestionRequest: Sendable, Equatable {
    /// IPC-side description of a single question; `id` has the same origin as the question `id`
    /// (i.e. the SlashVibe questionKey) in the rollout `request_user_input` parameters.
    public struct Question: Sendable, Equatable {
        public let id: String
        public let text: String

        /// The IPC side carries only the option label (the value domain of the answer payload).
        public let optionLabels: [String]

        public init(id: String, text: String, optionLabels: [String]) {
            self.id = id
            self.text = text
            self.optionLabels = optionLabels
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
}
