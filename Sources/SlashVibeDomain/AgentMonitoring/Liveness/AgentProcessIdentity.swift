import Foundation

/// Process identity kind: determines the rebind semantics when the identity changes. Orthogonal to signal reliability (`ProbeSignalReliability`),
/// and declared by each channel itself.
public enum AgentProcessKind: Sendable, Equatable, Hashable {
    /// The CLI window-holder process (`lsof` + TTY filter). A change of the window PID does not override the binding.
    case cliWindow

    /// The agent desktop app (GUI mode). Identity change = the agent program was restarted (a new process instance); accept it and rebind.
    case guiApp
}

/// Stable identity for repeatedly checking the same agent process.
///
/// A PID alone may be reused by the system; when the source can obtain the process launch time it must provide it too.
/// This value serves only liveness reconciliation and does not enter AgentPresence.
public struct AgentProcessIdentity: Sendable, Equatable, Hashable {
    public let pid: Int32
    public let launchTime: Date?
    public let kind: AgentProcessKind

    public init(pid: Int32, launchTime: Date?, kind: AgentProcessKind) {
        precondition(pid > 0, "process PID must be positive")
        self.pid = pid
        self.launchTime = launchTime
        self.kind = kind
    }
}
