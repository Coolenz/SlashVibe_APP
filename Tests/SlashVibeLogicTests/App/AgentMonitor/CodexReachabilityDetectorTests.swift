import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `CodexReachabilityDetector` as the channel probe (design/agents/codex.md "Perception"). The reachability state goes through the
/// memo, whose TTL is controlled by a clock a test moves between rounds.
///
/// - GUI open (Codex.app running) → every session is held by the app host process (pid + launchTime), and the CLI is ignored.
/// - CLI only (GUI not open) → a session whose file a window holds is held by that process (PID + launchTime); the rest are absent.
/// - All tools closed → every session is absent.
@Suite struct CodexReachabilityDetectorTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "cli-session")
    private let host = AgentHostProcess(
        pid: 9001, launchTime: Date(timeIntervalSince1970: 1_783_000_000)
    )
    private let processStart = Date(timeIntervalSince1970: 1_783_100_000)

    /// The fake rollout path must fall within the detector's session root domain
    /// (`~/.codex/sessions/**/rollout-*.jsonl`); the file itself need not exist.
    private var rolloutURL: URL {
        AgentMonitorPaths.codexSessionsDirectoryURL()
            .appendingPathComponent("2026/08/23/rollout-fixture.jsonl")
    }

    private final class FakeAppRunning: AgentAppRunStateSource, @unchecked Sendable {
        var host: AgentHostProcess?
        init(host: AgentHostProcess?) { self.host = host }
        func isRunning() async -> Bool { host != nil }
        func runningHostProcess() async -> AgentHostProcess? { host }
    }

    /// Fakes lsof (window holding) and ps (TTY exists) output; when holdingPID is nil both probes are empty.
    private func windowDetector(holdingPID: pid_t?, holding url: URL) -> CodexCLIWindowDetector {
        CodexCLIWindowDetector(runShell: { _, arguments in
            if arguments.contains("tty=") {
                return holdingPID != nil ? "ttys001" : nil
            }
            guard let holdingPID else { return nil }
            return "p\(holdingPID)\nf3\nn\(url.standardizedFileURL.path)\n"
        })
    }

    private func makeDetector(
        holdingPID: pid_t?,
        appRunning: FakeAppRunning,
        clock: ClockBox
    ) -> CodexReachabilityDetector {
        CodexReachabilityDetector(
            detector: windowDetector(holdingPID: holdingPID, holding: rolloutURL),
            appRunning: appRunning,
            processStartTime: { _ in processStart },
            clock: { [clock] in clock.now }
        )
    }

    /// The verdicts of one round for `sessions`, each followed by the same record file.
    private func verdicts(_ detector: CodexReachabilityDetector, _ sessions: [SessionID]) async -> [MergedLiveness] {
        let targets = sessions.map { LivenessProbeTarget(sessionID: $0, recordURL: rolloutURL) }
        return await detector.probe(targets).map(\.liveness)
    }

    @Test
    func guiOpenHoldsEverySessionByTheAppAndIgnoresTheCli() async {
        // GUI open: every session is reachable, identity = app host process (pid + launchTime).
        let held = SessionID(product: .codex, productSessionID: "held")
        let unheld = SessionID(product: .codex, productSessionID: "unheld")
        let detector = makeDetector(holdingPID: 42, appRunning: FakeAppRunning(host: host), clock: ClockBox())

        let verdicts = await verdicts(detector, [held, unheld])

        let identity = AgentProcessIdentity(pid: host.pid, launchTime: host.launchTime, kind: .guiApp)
        #expect(verdicts == [.alive(identity, reliability: .authoritative), .alive(identity, reliability: .authoritative)])
    }

    @Test
    func cliHeldSessionIsHeldByTheWindowProcess() async {
        // CLI only: the window-held session is held by that process (pid + launchTime).
        let detector = makeDetector(holdingPID: 42, appRunning: FakeAppRunning(host: nil), clock: ClockBox())

        #expect(await verdicts(detector, [sessionID]) == [
            .alive(AgentProcessIdentity(pid: 42, launchTime: processStart, kind: .cliWindow), reliability: .bestEffort)
        ])
    }

    @Test
    func unheldSessionWithoutGuiIsAbsent() async {
        // CLI-only mode: a session no window holds is outside the reachable domain → absent (authoritative).
        let detector = makeDetector(holdingPID: nil, appRunning: FakeAppRunning(host: nil), clock: ClockBox())

        #expect(await verdicts(detector, [sessionID]) == [.absent(.authoritative)])
    }

    @Test
    func guiReopenHoldsTheSessionByTheNewAppInstance() async {
        // The GUI closes and reopens: a new app instance (new pid + launchTime) → the hold carries the new identity. The clock moves
        // past the memo between the two rounds, as the engine's 3-second tick does.
        let appRunning = FakeAppRunning(host: nil)
        let clock = ClockBox()
        let detector = makeDetector(holdingPID: 42, appRunning: appRunning, clock: clock)

        let cliRound = await verdicts(detector, [sessionID])
        let reopened = AgentHostProcess(pid: 9003, launchTime: Date(timeIntervalSince1970: 1_783_200_000))
        appRunning.host = reopened
        clock.now = clock.now.addingTimeInterval(2)
        let guiRound = await verdicts(detector, [sessionID])

        #expect(cliRound == [
            .alive(AgentProcessIdentity(pid: 42, launchTime: processStart, kind: .cliWindow), reliability: .bestEffort)
        ])
        #expect(guiRound == [
            .alive(AgentProcessIdentity(pid: 9003, launchTime: reopened.launchTime, kind: .guiApp), reliability: .authoritative)
        ])
    }
}
