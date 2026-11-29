/// Plan approval request content provided by a source.
///
/// `anchor.key` has the same value as the outer `UserInputActivityObservation.requestKey`;
/// requestedAt is provided by the outer observation / Application. There is no `toolActivityKey`
/// field (plan approval is not necessarily tool-gated).
public struct PlanApprovalRequestObservation: Sendable, Equatable, Codable {
    public let anchor: PlanApprovalAnchor

    /// Whether SlashVibe currently has a usable channel to respond to this request; it is not the user's decision.
    public let responseCapability: UserInputResponseCapability

    /// Response options declared by the adapter per the provider contract; empty for sourceOnly.
    public let responseOptions: [PlanApprovalResponseOption]

    /// The plan content the Agent asks the user to approve.
    public let prompt: PlanApprovalPrompt

    public init(
        anchor: PlanApprovalAnchor,
        responseCapability: UserInputResponseCapability,
        responseOptions: [PlanApprovalResponseOption],
        prompt: PlanApprovalPrompt
    ) {
        precondition(!anchor.key.isEmpty, "anchor key must not be empty")
        if case .toolActivity(_, let toolName) = anchor {
            precondition(!toolName.isEmpty, "toolActivity anchor toolName must not be empty")
        }
        precondition(
            responseCapability != .dismissOnly,
            "PlanApprovalRequestObservation capability must be writeBack or sourceOnly"
        )
        if responseCapability == .sourceOnly {
            precondition(responseOptions.isEmpty, "sourceOnly plan approval observation must not declare response options")
        } else {
            precondition(!responseOptions.isEmpty, "writeBack plan approval observation must declare at least one response option")
        }
        precondition(
            Set(responseOptions.map(\.key)).count == responseOptions.count,
            "response option keys must be unique"
        )
        self.anchor = anchor
        self.responseCapability = responseCapability
        self.responseOptions = responseOptions
        self.prompt = prompt
    }
}
