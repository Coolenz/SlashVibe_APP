import Foundation

/// A request in which the Agent waits for the user to approve "switching from plan to execute".
///
/// Key differences from `ApprovalRequest`:
/// - Uses `anchor` rather than `toolActivityKey`: Claude is tool-gated, Codex is message-gated.
/// - `responseOptions` are declared by the adapter per the provider contract, not extracted from the wire.
/// - Does not write `ToolActivity.approvalRequestID` (that field is locked to `kind == .approval`).
public struct PlanApprovalRequest: Sendable, Equatable {
    public let id: UserInputID
    public let requestedAt: Date

    /// The request's anchor within the turn; `anchor.key` equals `id.requestKey`.
    public let anchor: PlanApprovalAnchor

    /// The current response capability confirmed by Application reconciliation;
    /// Presence is unaware of which source the capability comes from.
    public var responseCapability: UserInputResponseCapability

    /// The structured plan content the user needs for approval.
    public var prompt: PlanApprovalPrompt

    /// Writeback response options declared by the Adapter per the provider contract.
    /// `sourceOnly` must be empty; `writeBack` must be non-empty with unique keys.
    public let responseOptions: [PlanApprovalResponseOption]

    public init(
        id: UserInputID,
        requestedAt: Date,
        anchor: PlanApprovalAnchor,
        responseCapability: UserInputResponseCapability,
        prompt: PlanApprovalPrompt,
        responseOptions: [PlanApprovalResponseOption]
    ) {
        precondition(id.kind == .planApproval, "PlanApprovalRequest requires a planApproval UserInputID")
        precondition(id.requestKey == anchor.key, "id.requestKey must equal anchor.key")
        precondition(!anchor.key.isEmpty, "anchor key must not be empty")
        precondition(
            responseCapability != .dismissOnly,
            "PlanApprovalRequest capability must be writeBack or sourceOnly"
        )
        if case .toolActivity(_, let toolName) = anchor {
            precondition(!toolName.isEmpty, "toolActivity anchor toolName must not be empty")
        }
        if responseCapability == .sourceOnly {
            precondition(responseOptions.isEmpty, "sourceOnly plan approval must not declare response options")
        } else {
            precondition(!responseOptions.isEmpty, "writeBack plan approval must declare at least one response option")
        }
        precondition(
            Set(responseOptions.map(\.key)).count == responseOptions.count,
            "response option keys must be unique"
        )
        self.id = id
        self.requestedAt = requestedAt
        self.anchor = anchor
        self.responseCapability = responseCapability
        self.prompt = prompt
        self.responseOptions = responseOptions
    }
}
