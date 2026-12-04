public struct CodexIPCPendingApproval: Sendable, Equatable {
    public let route: CodexIPCApprovalRoute
    public let turnKey: String
    public let toolActivityKey: String
    public let prompt: ApprovalPrompt
    public let responseCapability: UserInputResponseCapability

    public init(
        route: CodexIPCApprovalRoute,
        turnKey: String,
        toolActivityKey: String,
        prompt: ApprovalPrompt,
        responseCapability: UserInputResponseCapability
    ) {
        precondition(!turnKey.isEmpty && !toolActivityKey.isEmpty)
        self.route = route
        self.turnKey = turnKey
        self.toolActivityKey = toolActivityKey
        self.prompt = prompt
        self.responseCapability = responseCapability
    }
}
