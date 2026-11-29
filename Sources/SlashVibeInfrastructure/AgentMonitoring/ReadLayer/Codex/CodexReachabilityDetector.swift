import Foundation
import SlashVibeDomain

/// Codex reachability probe memo (design/read-layer.md section "A6 Unified read layer").
///
/// Liveness evidence and the ingress reachability gate share the same set of process probes (lsof CLI windows + GUI
/// host process). This type is the sole owner of these probes: within the TTL
/// the same snapshot is reused and a real probe runs only on timeout — at most one lsof + one GUI process query per window.
///
/// Probing is best-effort (lsof can jitter, tolerated by the consumer's external-probe holding window); it holds no business source of truth,
/// does no liveness merge judgment, and does not know sessions.
public actor CodexReachabilityDetector {

    /// Output of one reachability probe round: the CLI window set + the GUI host process identity (nil if not open).
    /// `guiHost != nil` means the GUI is running (the host identity is used for liveness rebinding and zombie-turn death judgment).
    public struct Snapshot: Sendable {
        public let windows: [CodexCLIWindowDetector.CLIWindow]
        public let guiHost: AgentHostProcess?

        public init(windows: [CodexCLIWindowDetector.CLIWindow], guiHost: AgentHostProcess?) {
            self.windows = windows
            self.guiHost = guiHost
        }
    }

    private let detector: CodexCLIWindowDetector
    private let appRunning: any AgentAppRunStateSource
    private let sessionRootURL: URL
    private let clock: @Sendable () -> Date
    private var cache: (snapshot: Snapshot, at: Date)?
    /// Probe result cache TTL: a single manifest TTL tick can deliver hundreds of entries, and probing
    /// per entry is unacceptable; the same probe result is reused within 1s (the engine tick and the event tick each refresh).
    private static let cacheTTL: TimeInterval = 1

    public init(
        detector: CodexCLIWindowDetector = CodexCLIWindowDetector(),
        appRunning: any AgentAppRunStateSource,
        sessionRootURL: URL = AgentMonitorPaths.codexSessionsDirectoryURL(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.detector = detector
        self.appRunning = appRunning
        self.sessionRootURL = sessionRootURL
        self.clock = clock
    }

    /// Current reachability (TTL memo). Multiple consumers on the same tick (ingress's per-entry gate, liveness
    /// per-round evidence) get the same probe result. Concurrent calls at the instant the cache expires may each probe once
    /// — a best-effort signal, with no need for mutual exclusion.
    public func snapshot(forceRefresh: Bool = false) async -> Snapshot {
        let now = clock()
        if !forceRefresh, let cached = cache, now.timeIntervalSince(cached.at) < Self.cacheTTL {
            return cached.snapshot
        }
        let guiHost = await appRunning.runningHostProcess()
        let windows = detector.detect(sessionRootURL: sessionRootURL)
        let result = Snapshot(windows: windows, guiHost: guiHost)
        cache = (result, now)
        return result
    }
}
