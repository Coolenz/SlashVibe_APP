import SlashVibeDomain

/// The Screen submits answers only through this narrow port, which have already been validated against the current Agent Monitor source of truth.
public protocol AgentMonitorQuestionPort: Sendable {
    func submit(_ submission: QuestionSubmission) async throws
}


extension AgentMonitorCoordinator: AgentMonitorQuestionPort {}
