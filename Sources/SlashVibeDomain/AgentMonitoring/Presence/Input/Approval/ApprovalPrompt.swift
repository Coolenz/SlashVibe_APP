/// The minimum content the user needs to decide whether to approve an operation.
///
/// The generic, localized "approval needed" title is provided by Presentation;
/// only the business content the agent provided, normalized and redacted by Observation, is stored here.
public struct ApprovalPrompt: Sendable, Equatable, Codable {
    /// The structured operation the user is about to allow or deny.
    public let operation: AgentOperation

    /// The reason for the request given by the Agent / tool; nil when the source does not provide one.
    public let reason: String?

    public init(
        operation: AgentOperation,
        reason: String? = nil
    ) {
        precondition(reason?.isEmpty != true, "reason must be nil or non-empty")
        self.operation = operation
        self.reason = reason
    }
}
