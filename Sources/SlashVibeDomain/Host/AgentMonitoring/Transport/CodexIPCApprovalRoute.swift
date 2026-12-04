public struct CodexIPCApprovalRoute: Sendable, Equatable, Hashable {
    public enum Method: String, Sendable, Hashable {
        case command = "item/commandExecution/requestApproval"
        case file = "item/fileChange/requestApproval"
        /// MCP elicitation family (tool approval / form / verification share one request method);
        /// writeback goes through `thread-follower-submit-mcp-server-elicitation-response`,
        /// which differs from the decision method for command/file.
        case elicitation = "mcpServer/elicitation/request"
    }

    public let conversationID: String
    public let requestID: CodexIPCRequestID
    public let method: Method
    /// Opaque connection/owner epoch; old routes cannot write through a new owner.
    public let epoch: String

    public var requestKey: String {
        switch requestID {
        case .int(let value): return "codex-ipc:int:\(value)"
        case .string(let value): return "codex-ipc:string:\(value)"
        }
    }

    public init(conversationID: String, requestID: CodexIPCRequestID, method: Method, epoch: String) {
        self.conversationID = conversationID
        self.requestID = requestID
        self.method = method
        self.epoch = epoch
    }
}
