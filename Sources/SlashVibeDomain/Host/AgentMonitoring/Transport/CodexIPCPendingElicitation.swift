/// A pending entry of the snapshot `mcpServer/elicitation/request` node after adapter classification.
///
/// Classification takes `_meta.codex_approval_kind` first and mode second (within the form family,
/// an empty/non-empty requestedSchema only goes into prompt.detail and does not affect where the kind lands),
/// **not by method name** (tool approval / form / verification share one method); the authoritative rules are in
/// `docs/modules/AgentMonitoring/design/agents/codex-contracts.md` "MCP elicitation". Capability is not modeled here:
/// the approval family is always writeBack-capable and userAction is always dismissOnly (decline/cancel are proven
/// reachable); when route registration fails, ingress downgrades to sourceOnly — isomorphic to native tool approval.
public struct CodexIPCPendingElicitation: Sendable, Equatable {
    /// The business content after classification, which determines the card kind and writeback capability.
    public enum Content: Sendable, Equatable {
        /// `mcp_tool_call` tool approval (an empty schema, pure confirmation). `availablePersistence`
        /// has had `always` filtered out (the island does not offer a cross-session authorization tier).
        case mcpToolApproval(
            prompt: ApprovalPrompt,
            availablePersistence: Set<ApprovalPersistence>
        )

        /// An external-handling reminder (form jumps to the main window / original-app verification); the main action is completed elsewhere.
        case userAction(prompt: UserActionPrompt)
    }

    public let route: CodexIPCApprovalRoute
    public let turnKey: String

    /// The name of the MCP server that initiated the request (wire params `serverName`); the basis for the userAction card face
    /// attributing "who is asking the user to act".
    public let serverName: String

    public let content: Content

    public init(
        route: CodexIPCApprovalRoute,
        turnKey: String,
        serverName: String,
        content: Content
    ) {
        self.route = route
        self.turnKey = turnKey
        self.serverName = serverName
        self.content = content
    }
}
