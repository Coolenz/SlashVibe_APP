import Foundation
import SlashVibeDomain

/// Codex reachability probe (design/mechanisms.md "Process probes"): the one owner of the process facts a round states, and the
/// agent's channel probe for the liveness evidence.
///
/// One round runs `lsof` once and looks the desktop app up once, and states both: the CLI windows that hold rollout files and the
/// desktop app instance. Discovery, the admission gate, the jump anchor, the liveness evidence and the token widgets read the same
/// memo through `ReachabilityMemo`.
///
/// Probing is best effort (lsof can jitter, tolerated by the consumer's external-probe holding window); it holds no business source of truth,
/// does no liveness merge judgment, and does not know sessions.
public actor CodexReachabilityDetector: ChannelProbe {

    /// Output of one reachability probe round: the CLI window set + the GUI host process identity (nil if not open).
    /// `guiHost != nil` means the GUI is running (the host identity is used for liveness rebinding and zombie-turn death judgment).
    public struct Snapshot: Sendable {
        public let windows: [CodexCLIWindowDetector.CLIWindow]
        public let guiHost: AgentHostProcess?

        public init(windows: [CodexCLIWindowDetector.CLIWindow], guiHost: AgentHostProcess?) {
            self.windows = windows
            self.guiHost = guiHost
        }

        /// Whether the Codex desktop app is running (the GUI-open signal).
        public var guiRunning: Bool { guiHost != nil }

        /// Whether an agent program runs (design/agents/codex.md "Discovery"): the desktop app or a CLI window.
        public var agentProgramRunning: Bool { guiHost != nil || !windows.isEmpty }
    }

    private let detector: CodexCLIWindowDetector
    private let appRunning: any AgentAppRunStateSource
    private let sessionRootURL: URL
    private let processStartTime: @Sendable (pid_t) -> Date?
    private let clock: @Sendable () -> Date
    private var memo = ReachabilityMemo<Snapshot>()

    public init(
        detector: CodexCLIWindowDetector = CodexCLIWindowDetector(),
        appRunning: any AgentAppRunStateSource,
        sessionRootURL: URL = AgentMonitorPaths.codexSessionsDirectoryURL(),
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { ProcessStartTime.forPID($0) },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.detector = detector
        self.appRunning = appRunning
        self.sessionRootURL = sessionRootURL
        self.processStartTime = processStartTime
        self.clock = clock
    }

    /// The facts of the current round. `forceRefresh` probes even when the memo is fresh.
    public func snapshot(forceRefresh: Bool = false) async -> Snapshot {
        let now = clock()
        if !forceRefresh, let memoized = memo.memoized(now: now) {
            return memoized
        }
        let guiHost = await appRunning.runningHostProcess()
        let snapshot = Snapshot(windows: detector.detect(sessionRootURL: sessionRootURL), guiHost: guiHost)
        memo.memoize(snapshot, now: now)
        return snapshot
    }

    // MARK: - Channel probe

    /// The two channels of one round for each target (design/agents/codex.md "Perception"), GUI first: an open GUI makes every
    /// session reachable (the idle baseline) and the CLI holding does not compete with it. With the GUI closed, a session whose
    /// record file a CLI window holds is held by that process; every other session is absent.
    ///
    /// The TTY filter is applied by `lsof` detection: a resident app-server that holds a rollout file without a TTY is a resource
    /// cache and means no window.
    public func probe(_ targets: [LivenessProbeTarget]) async -> [SessionProbeResult] {
        let facts = await snapshot()

        var pidByPath: [String: pid_t] = [:]
        for window in facts.windows {
            pidByPath[window.rolloutURL.standardizedFileURL.path] = window.pid
        }

        return targets.map { target in
            let guiResult = DesktopAppChannelProbe.result(host: facts.guiHost)
            let cliResult: ProbeResult
            if let recordURL = target.recordURL,
               let pid = pidByPath[recordURL.standardizedFileURL.path] {
                cliResult = .held(
                    AgentProcessIdentity(pid: pid, launchTime: processStartTime(pid), kind: .cliWindow),
                    reliability: .bestEffort)
            } else {
                cliResult = .absent(.authoritative)
            }
            return SessionProbeResult(sessionID: target.sessionID, channels: [guiResult, cliResult])
        }
    }
}
