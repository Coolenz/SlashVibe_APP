import Foundation

/// An operation request the Agent is waiting on the user to allow or deny.
///
/// It always gates a Tool call within the same turn: `toolActivityKey` points to that Tool's
/// `activityKey` (`tool_use_id`); request identity can differ from tool identity.
public struct ApprovalRequest: Sendable, Equatable {
    public let id: UserInputID
    public let requestedAt: Date

    /// The `activityKey` (native tool_use_id / call_id) of the gated Tool within the same turn.
    public let toolActivityKey: String
    public let resolutionAuthority: ApprovalResolutionAuthority

    /// The current response capability confirmed by Application reconciliation;
    /// Presence is unaware of which source the capability comes from.
    public var responseCapability: UserInputResponseCapability

    /// Validity tiers the Agent declares and SlashVibe allows to be submitted (always ⊆ {session};
    /// always is filtered by the adapter, see ApprovalPersistence). Empty set = allow once only.
    public var availablePersistence: Set<ApprovalPersistence>

    /// Normalized, safely displayable content the user needs to make a decision.
    public var prompt: ApprovalPrompt

    public init(
        id: UserInputID,
        requestedAt: Date,
        toolActivityKey: String,
        responseCapability: UserInputResponseCapability,
        prompt: ApprovalPrompt,
        resolutionAuthority: ApprovalResolutionAuthority = .toolOrSource,
        availablePersistence: Set<ApprovalPersistence> = []
    ) {
        precondition(id.kind == .approval, "ApprovalRequest requires an approval UserInputID")
        precondition(!toolActivityKey.isEmpty, "toolActivityKey must not be empty")
        precondition(
            responseCapability != .dismissOnly,
            "ApprovalRequest capability must be writeBack or sourceOnly"
        )
        self.id = id
        self.requestedAt = requestedAt
        self.toolActivityKey = toolActivityKey
        self.resolutionAuthority = resolutionAuthority
        self.responseCapability = responseCapability
        self.availablePersistence = availablePersistence
        self.prompt = prompt
    }
}
