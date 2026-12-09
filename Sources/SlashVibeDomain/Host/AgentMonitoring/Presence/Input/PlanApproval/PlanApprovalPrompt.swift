/// The minimum content needed for the Agent to ask the user to approve a plan.
///
/// The generic, localized "plan approval" title is provided by Presentation; here we store only the plan body the agent provided,
/// normalized and redacted by Observation.
public struct PlanApprovalPrompt: Sendable, Equatable, Codable {
    /// The plan body proposed by the Agent (Claude `ExitPlanMode` plan / Codex `<proposed_plan>`), or nil when the agent
    /// kept its plan on its own surface and sent none with the request. A surface that shows plan bodies says so; it never
    /// invents one (design/reduction.md "Plan approval").
    public let plan: String?

    public init(plan: String?) {
        precondition(plan != "", "plan must not be empty when present")
        self.plan = plan
    }
}
