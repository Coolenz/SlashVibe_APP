import SlashVibeDomain

/// Write-back pipeline diagnostic events: stage results from island submission → `UserInputWritebackPort`.
///
/// The Application layer does not depend on logging facilities; Composition consumes `AgentMonitorCoordinator.writebackEvents`
/// into the agent log. When troubleshooting "island click does nothing" problems (such as a Write approval after rewind
/// whose write-back never reached the relay, an in-app hang cured by restart), aligning this event stream + the transport write log +
/// the island entry log across the three layers locates which layer the breakpoint is in.
public struct AgentWritebackEvent: Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        /// writebackPort returned normally: the wire has been handed to the transport layer for writing.
        case submitted
        /// No live route: the request is still pending, but can no longer be submitted from SlashVibe.
        case routeUnavailable
        /// Transport-layer write failed (connection missing / write failure).
        case transportFailed
    }

    public let kind: UserInputKind

    /// `UserInputID.requestKey` (the bound tool_use_id, or an identity with the `unbound:` prefix).
    public let requestKey: String

    public let stage: Stage

    public init(kind: UserInputKind, requestKey: String, stage: Stage) {
        self.kind = kind
        self.requestKey = requestKey
        self.stage = stage
    }
}
