import Foundation

/// Host process identity: the currently running agent desktop app instance (`pid` + launch time).
///
/// `launchTime` distinguishes different instances of the same bundle id (reopening after a force-quit is always a new instance, and PID reuse
/// is also resolved by `launchTime`): a change of the probe-bound identity = the agent program restarted, accept the rebind and
/// trigger the zombie-turn check (design/perception.md "End and presence contact", "Zombie-turn check").
public struct AgentHostProcess: Sendable, Equatable {
    public let pid: Int32
    public let launchTime: Date?

    public init(pid: Int32, launchTime: Date?) {
        precondition(pid > 0, "host process PID must be positive")
        self.pid = pid
        self.launchTime = launchTime
    }
}

/// Probe whether the agent desktop app is running (the GUI-open signal).
///
/// The scan range follows the agent program's run state: the existence of the agent app process decides "all unarchived sessions are visible" (the idle baseline).
/// The naming is generic and serves multiple agents — Infrastructure's probe port is not bound to Codex-specific logic,
/// and the App layer injects an implementation using `NSRunningApplication` per agent bundle id.
public protocol AgentAppRunStateSource: Sendable {
    /// Whether the current agent app is running.
    func isRunning() async -> Bool

    /// The identity of the currently running agent app host process; returns nil when the app is not running.
    ///
    /// Source of the probe-bound identity: app restart (reopen after force-quit) → new `pid` + `launchTime`,
    /// and an identity change triggers the rebind and the zombie-turn check (design/perception.md "Zombie-turn check"). The probe port must be able to provide
    /// `launchTime` after every app launch (instance distinction and the rebind verdict depend on it).
    func runningHostProcess() async -> AgentHostProcess?
}
