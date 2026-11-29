import Foundation

/// A concrete tool operation the Agent performs within one turn.
public struct ToolActivity: Sendable, Equatable {
    public let id: TurnActivityID
    public let startedAt: Date
    public private(set) var operation: AgentOperation

    /// Back-reference written by Application after a Permission is bound to this Tool;
    /// it does not come from the Tool observation, and must not be inferred as approved at PreToolUse time.
    public private(set) var approvalRequestID: UserInputID?

    public private(set) var state: ExecutionActivityState

    public init(
        id: TurnActivityID,
        startedAt: Date,
        operation: AgentOperation,
        approvalRequestID: UserInputID? = nil,
        state: ExecutionActivityState = .running
    ) {
        precondition(id.kind == .tool, "ToolActivity requires a tool activity ID")
        if let approvalRequestID {
            precondition(
                approvalRequestID.kind == .approval,
                "ToolActivity can only reference an approval request"
            )
            precondition(
                approvalRequestID.turnID == id.turnID,
                "tool and approval request must belong to the same turn"
            )
            precondition(
                approvalRequestID.requestKey == id.activityKey,
                "approval requestKey must equal this tool activityKey"
            )
        }
        self.id = id
        self.startedAt = startedAt
        self.operation = operation
        self.approvalRequestID = approvalRequestID
        self.state = state
    }

    /// incoming has already had cross-source content-priority normalization done by Application.
    public func merging(_ incoming: Self) -> Self {
        precondition(id == incoming.id, "cannot merge different tool activities")
        return Self(
            id: id,
            startedAt: min(startedAt, incoming.startedAt),
            operation: incoming.operation,
            approvalRequestID: Self.mergeApprovalRequestID(
                approvalRequestID,
                incoming.approvalRequestID
            ),
            state: state.merging(incoming.state)
        )
    }

    private static func mergeApprovalRequestID(
        _ existing: UserInputID?,
        _ incoming: UserInputID?
    ) -> UserInputID? {
        if let existing, let incoming {
            precondition(
                existing == incoming,
                "one tool activity cannot reference different approval requests"
            )
        }
        return incoming ?? existing
    }

    /// On turn `.aborted` the reducer force-closes: writes `.running` to `.aborted`.
    /// Called only on the path that is an inevitable consequence of a turn terminal (not a provider signal); an already-terminal state is not changed.
    mutating func forceCloseToAborted(at endedAt: Date) {
        guard case .running = state else { return }
        state = .aborted(at: endedAt)
    }
}
