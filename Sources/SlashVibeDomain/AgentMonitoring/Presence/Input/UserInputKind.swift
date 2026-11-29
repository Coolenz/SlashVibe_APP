/// The kind of decision the Agent currently asks the user for.
public enum UserInputKind: Hashable, Sendable, Codable {
    /// The user needs to allow or deny a tool/system operation once.
    case approval

    /// The user needs to answer one or more questions.
    case question

    /// The user needs to approve the plan for the agent to switch from plan to execute.
    case planApproval

    /// A reminder whose main action the user must complete outside SlashVibe
    /// (MCP form jumps to the main window, open-link authorization, original-app identity verification).
    case userAction
}
