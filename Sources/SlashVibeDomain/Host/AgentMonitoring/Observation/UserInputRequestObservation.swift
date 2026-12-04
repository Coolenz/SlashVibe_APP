/// Content of an approval / question / planApproval / userAction request provided by a source.
///
/// Request identity and tool identity may differ for native approvals.
/// turnKey and timestamps are supplied by the enclosing AgentObservation.
public enum UserInputRequestObservation: Sendable, Equatable, Codable {
    case approval(ApprovalRequestObservation)
    case question(QuestionRequestObservation)
    case planApproval(PlanApprovalRequestObservation)
    case userAction(UserActionRequestObservation)

    public var kind: UserInputKind {
        switch self {
        case .approval:
            return .approval
        case .question:
            return .question
        case .planApproval:
            return .planApproval
        case .userAction:
            return .userAction
        }
    }

    /// An identity key with the same value as `UserInputID.requestKey`.
    /// approval = requestKey; question = anchor.key (sync question tool activityKey /
    /// async question message entry id); planApproval = anchor.key; userAction =
    /// elicitationKey (elicitation requestId stringified).
    public var anchorKey: String {
        switch self {
        case .approval(let approval):
            return approval.requestKey
        case .question(let question):
            return question.anchor.key
        case .planApproval(let plan):
            return plan.anchor.key
        case .userAction(let external):
            return external.elicitationKey
        }
    }

    /// The same-turn Tool activityKey of a tool-gated request.
    /// Plan approval is not necessarily tool-gated, an async question has no tool activity, and userAction
    /// has no tool gating; callers should use `anchorKey` instead.
    public var toolActivityKey: String {
        switch self {
        case .approval(let approval):
            return approval.toolActivityKey
        case .question(let question):
            return question.anchor.key
        case .planApproval(let plan):
            return plan.anchor.key
        case .userAction:
            return ""
        }
    }
}
