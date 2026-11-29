/// Native desktop approvals have their own subscription lease, independent of questions.
public protocol CodexIPCApprovalPort: Sendable {
    var approvalEvents: AsyncStream<CodexIPCApprovalEvent> { get }
    func followApprovals(conversationID: String) async
    func unfollowApprovals(conversationID: String) async
    func submitApproval(
        route: CodexIPCApprovalRoute,
        decision: ApprovalDecision
    ) async throws(CodexIPCApprovalError)

    /// MCP elicitation tool-approval writeback: for accept the content is always an empty object, for decline always
    /// null; the persist tier is session only (always has already been filtered out outside Domain).
    func submitElicitationApproval(
        route: CodexIPCApprovalRoute,
        decision: ApprovalDecision,
        persistence: ApprovalPersistence?
    ) async throws(CodexIPCApprovalError)

    /// userAction cancel writeback (decline / cancel, content always null).
    func submitElicitationDismissal(
        route: CodexIPCApprovalRoute,
        action: UserActionDismissal.Action
    ) async throws(CodexIPCApprovalError)
}

public enum CodexIPCApprovalError: Error, Sendable, Equatable {
    case unavailable
    case rejected
    case outcomeUnknown
}

public enum CodexIPCApprovalEvent: Sendable, Equatable {
    /// Complete pending list, after snapshot or contiguous patches have been applied.
    /// elicitations is the classification result of the MCP elicitation family (the ignored family is
    /// logged with a reason on the adapter side and does not enter the list).
    case synchronized(
        conversationID: String,
        requests: [CodexIPCPendingApproval],
        elicitations: [CodexIPCPendingElicitation]
    )
    /// Loss of authority is not evidence that any request has been resolved.
    case invalidated(conversationID: String)
}
