/// Description of the Codex async-question steer writeback channel held by the `AgentWritebackCoordinator` routing source of truth.
///
/// An async question (`request_user_input_async`) has no pending server request, and the writeback handle
/// carries no JSON-RPC id: `conversationID` + `cwd` (the minimum
/// required fields to construct `restoreMessage`, proven on a real device) constitute the channel. `questionTextsByKey` is the envelope's
/// advisory field for question-face copy (desktop parsing recognizes only `questionItemId`).
public struct CodexIPCSteerRoute: Sendable, Equatable {

    public let conversationID: String
    public let cwd: String

    /// questionKey (== the desktop question identity string) → question-face copy.
    public let questionTextsByKey: [String: String]

    public init(
        conversationID: String,
        cwd: String,
        questionTextsByKey: [String: String]
    ) {
        precondition(!conversationID.isEmpty, "conversationID must not be empty")
        precondition(!cwd.isEmpty, "cwd must not be empty")
        self.conversationID = conversationID
        self.cwd = cwd
        self.questionTextsByKey = questionTextsByKey
    }

    public func questionText(questionKey: String) -> String {
        questionTextsByKey[questionKey] ?? ""
    }
}
