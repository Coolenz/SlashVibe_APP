import SlashVibeDomain

/// Reasons the reducer rejects an observation.
///
/// These cases indicate that source data contradict each other or business identity association is wrong. The reducer does not modify the Registry
/// and produces no Effect; the outer layer only needs to record diagnostics.
public enum AgentObservationRejection: Sendable, Equatable {
    /// Two observations have the same time and evidence but provide different content.
    case samePriorityContentConflict

    /// The same Activity ID points at a different operation, subagent or approval.
    case activityIdentityConflict(TurnActivityID)

    /// The same UserInput ID corresponds to a different operation or Question structure.
    case userInputIdentityConflict(UserInputID)

    /// The same Approval is explicitly reported as two different decisions.
    case approvalDecisionConflict(UserInputID)
}
