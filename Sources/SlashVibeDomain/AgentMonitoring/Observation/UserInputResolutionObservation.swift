/// The business result provided when a source reports that an approval / question / userAction request has ended its wait.
///
/// Time is provided by the outer AgentObservation.occurredAt. This type does not record whether the user acted through
/// SlashVibe or the original agent; channel auditing belongs to Application.
public enum UserInputResolutionObservation: Sendable, Equatable, Codable {
    /// The source explicitly provides the approval decision.
    case approval(ApprovalDecision)

    /// The source explicitly confirms the question has been answered, but the answer does not need to be written into Presence.
    case questionAnswered

    /// The source explicitly provides the userAction cancel action (decline / cancel).
    case userActionDismissed(action: UserActionDismissal.Action)

    /// The source only confirms the request is no longer waiting; the specific decision or answer is unknown.
    case resolvedAtSource
}
