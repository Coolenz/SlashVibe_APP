import Foundation

/// A request the Agent is currently waiting on the user to handle.
public enum UserInputRequest: Sendable, Equatable {
    case approval(ApprovalRequest)
    case question(QuestionRequest)
    case planApproval(PlanApprovalRequest)
    case userAction(UserActionRequest)

    public var id: UserInputID {
        switch self {
        case .approval(let request):
            return request.id
        case .question(let request):
            return request.id
        case .planApproval(let request):
            return request.id
        case .userAction(let request):
            return request.id
        }
    }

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

    public var requestedAt: Date {
        switch self {
        case .approval(let request):
            return request.requestedAt
        case .question(let request):
            return request.requestedAt
        case .planApproval(let request):
            return request.requestedAt
        case .userAction(let request):
            return request.requestedAt
        }
    }
}
