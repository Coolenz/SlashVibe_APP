import Foundation

/// A set of questions the Agent is waiting on the user to answer.
///
/// The anchor distinguishes sync from async questions (see `QuestionAnchor`): a sync question is anchored to the same-turn Tool's
/// `activityKey` (on the hook path, AskUserQuestion / request_user_input is preceded by
/// PreToolUse); an async question is anchored to the id of the assistant message entry that carries the questions.
public struct QuestionRequest: Sendable, Equatable {
    public let id: UserInputID
    public let requestedAt: Date

    /// Request identity anchor; `key` equals `id.requestKey`.
    public let anchor: QuestionAnchor

    /// The current response capability confirmed by Application reconciliation;
    /// Presence is unaware of which source the capability comes from.
    public var responseCapability: UserInputResponseCapability

    /// The structured question content the user needs to complete the answers.
    public var prompt: QuestionPrompt

    public init(
        id: UserInputID,
        requestedAt: Date,
        anchor: QuestionAnchor,
        responseCapability: UserInputResponseCapability,
        prompt: QuestionPrompt
    ) {
        precondition(id.kind == .question, "QuestionRequest requires a question UserInputID")
        precondition(!anchor.key.isEmpty, "anchor key must not be empty")
        precondition(
            responseCapability != .dismissOnly,
            "QuestionRequest capability must be writeBack or sourceOnly"
        )
        precondition(
            id.requestKey == anchor.key,
            "QuestionRequest.id.requestKey must equal anchor key"
        )
        precondition(
            prompt.questions.allSatisfy { $0.id.requestID == id },
            "every question must belong to this request"
        )
        self.id = id
        self.requestedAt = requestedAt
        self.anchor = anchor
        self.responseCapability = responseCapability
        self.prompt = prompt
    }
}
