/// An observation provided by a source for one approval / question / planApproval / userAction
/// request in the current turn.
///
/// `requestKey` uses the same value as `UserInputID.requestKey`, and for tool-gated requests
/// can be independent of the bound Tool's `activityKey` (native approvals use a separate request ID);
/// for planApproval it equals `anchor.key`; for userAction it equals the elicitation requestId
/// stringified. Application uses the Payload's turnKey to construct the TurnID, then uses kind
/// to construct the full UserInputID.
public struct UserInputActivityObservation: Sendable, Equatable, Codable {
    public let requestKey: String
    public let kind: UserInputKind
    public let update: UserInputActivityUpdate

    public init(
        requestKey: String,
        kind: UserInputKind,
        update: UserInputActivityUpdate
    ) {
        precondition(!requestKey.isEmpty, "requestKey must not be empty")

        switch (kind, update) {
        case (.approval, .requested(let request)):
            precondition(
                request.kind == .approval,
                "approval observation requires an approval request"
            )
            precondition(
                request.anchorKey == requestKey,
                "requestKey must equal request anchorKey"
            )

        case (.question, .requested(let request)):
            precondition(
                request.kind == .question,
                "question observation requires a question request"
            )
            precondition(
                request.anchorKey == requestKey,
                "requestKey must equal request anchorKey"
            )

        case (.planApproval, .requested(let request)):
            precondition(
                request.kind == .planApproval,
                "planApproval observation requires a planApproval request"
            )
            precondition(
                request.anchorKey == requestKey,
                "requestKey must equal planApproval anchor key"
            )

        case (.userAction, .requested(let request)):
            precondition(
                request.kind == .userAction,
                "userAction observation requires a userAction request"
            )
            precondition(
                request.anchorKey == requestKey,
                "requestKey must equal userAction elicitation key"
            )

        case (.approval, .resolved(.approval)),
             (.question, .resolved(.questionAnswered)),
             (.userAction, .resolved(.userActionDismissed)),
             (_, .resolved(.resolvedAtSource)):
            break

        case (.question, .questionAnswers):
            break

        default:
            preconditionFailure("user input update does not match observation kind")
        }

        self.requestKey = requestKey
        self.kind = kind
        self.update = update
    }
}
