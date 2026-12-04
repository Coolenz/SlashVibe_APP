import Foundation

/// The reason a user input request has stopped waiting.
///
/// A resolution can be produced only after a SlashVibe writeback succeeds or the source explicitly reports the request resolved.
/// Presence records the business result, not which UI the user used to complete the operation.
public enum UserInputResolution: Sendable, Equatable {
    /// Approval was resolved with an explicit decision; the result can come from SlashVibe or the original agent.
    case approval(decision: ApprovalDecision, at: Date)

    /// Question was answered; the result can come from SlashVibe or the original agent.
    case questionAnswered(at: Date)

    /// UserAction was resolved by a cancel action (decline / cancel) submitted from SlashVibe.
    case userActionDismissed(action: UserActionDismissal.Action, at: Date)

    /// The request is no longer waiting in the original agent, but the specific answer or decision is unknown.
    case resolvedAtSource(at: Date)

    public var resolvedAt: Date {
        switch self {
        case .approval(_, let at), .questionAnswered(let at),
             .userActionDismissed(_, let at), .resolvedAtSource(let at):
            return at
        }
    }
}
