/// The minimum content needed for the Agent to ask the user to approve a plan.
///
/// The generic, localized "plan approval" title is provided by Presentation; here we store only the plan body the agent provided,
/// normalized and redacted by Observation.
public struct PlanApprovalPrompt: Sendable, Equatable, Codable {
    /// The plan body proposed by the Agent (Claude `ExitPlanMode` plan / Codex `<proposed_plan>`).
    public let plan: String

    public init(plan: String) {
        precondition(!plan.isEmpty, "plan must not be empty")
        self.plan = plan
    }
}
