import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// `ClaudeReachabilityDetector`: the process facts of one round, probed once per round (design/mechanisms.md "Process probes").
@Suite struct ClaudeReachabilityDetectorTests {

    private final class ProcessSet: @unchecked Sendable {
        var pids: [Int32] = []
        let probes = ProbeCounter()

        /// The detector's `pgrep`: counts its runs and answers the process set of the moment.
        var detector: ClaudeProcessDetector {
            let box = self
            return ClaudeProcessDetector(runExecutable: { _, _ in
                box.probes.increment()
                return box.pids.map(String.init).joined(separator: "\n")
            })
        }
    }

    private let clock = ClockBox()

    private func makeDetector(_ processes: ProcessSet, guiRunning: Bool = false) -> ClaudeReachabilityDetector {
        ClaudeReachabilityDetector(
            processDetector: processes.detector,
            appRunning: MutableAppRunning(guiRunning),
            clock: { [clock] in clock.now }
        )
    }

    @Test
    func readersOfOneRoundShareOneProbe() async {
        let processes = ProcessSet()
        processes.pids = [5001]
        let detector = makeDetector(processes, guiRunning: true)

        let first = await detector.snapshot()
        let second = await detector.snapshot()

        #expect(first.livePIDs == [5001])
        #expect(first.host?.pid == 1000)
        #expect(second == first)
        #expect(processes.probes.value == 1)
    }

    @Test
    func nextRoundProbesAgainAndReadsTheNewProcesses() async {
        let processes = ProcessSet()
        processes.pids = [5001]
        let detector = makeDetector(processes)
        let first = await detector.snapshot()

        processes.pids = [5002]
        #expect(await detector.snapshot() == first)

        clock.now = clock.now.addingTimeInterval(ReachabilityMemo<Int>.roundTTL + 1)
        #expect(await detector.snapshot().livePIDs == [5002])
        #expect(processes.probes.value == 2)
    }

    @Test
    func forcedRefreshProbesWithinTheRound() async {
        // The token widgets force a refresh after a consent change: the fact must not wait for the memo to expire.
        let processes = ProcessSet()
        processes.pids = [5001]
        let detector = makeDetector(processes)
        _ = await detector.snapshot()

        processes.pids = [5002]
        #expect(await detector.snapshot(forceRefresh: true).livePIDs == [5002])
        #expect(processes.probes.value == 2)
    }

    enum Arrangement: Sendable, CaseIterable {
        case nothingRuns, processOnly, desktopOnly

        var livePIDs: [Int32] { self == .processOnly ? [5001] : [] }
        var guiRunning: Bool { self == .desktopOnly }
        var agentProgramRunning: Bool { self != .nothingRuns }
    }

    @Test(arguments: Arrangement.allCases)
    func agentProgramRunsWhileAProcessOrTheDesktopAppRuns(arrangement: Arrangement) async {
        let processes = ProcessSet()
        processes.pids = arrangement.livePIDs
        let snapshot = await makeDetector(processes, guiRunning: arrangement.guiRunning).snapshot()

        #expect(snapshot.agentProgramRunning == arrangement.agentProgramRunning)
        #expect(snapshot.guiRunning == arrangement.guiRunning)
    }

    // MARK: - Channel probe

    private let probedSessionID = SessionID(product: .claudeCode, productSessionID: "session-1")
    private let probedFileURL = URL(fileURLWithPath: "/tmp/proj/session-1.jsonl")

    private static var nowMillis: Double { 1_783_000_000_000 }

    /// CLI holding identity (external probe bestEffort).
    private func cliIdentity(pid: Int32, launchTime: Date?) -> AgentProcessIdentity {
        AgentProcessIdentity(pid: pid, launchTime: launchTime, kind: .cliWindow)
    }

    /// GUI host holding (authoritative).
    private func guiVerdict(_ host: AgentHostProcess) -> MergedLiveness {
        .alive(
            AgentProcessIdentity(pid: host.pid, launchTime: host.launchTime, kind: .guiApp),
            reliability: .authoritative)
    }

    /// Runs one round of the channel probe over `files` (session → record), with the registry and the GUI store read from fixtures.
    private func verdicts(
        files: [SessionID: URL]? = nil,
        registryEntries: [(pid: String, fields: [String: Any])],
        livePIDs: [Int32],
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { _ in nil },
        registryDirectoryExists: Bool = true,
        appRunning: StubAppRunning = StubAppRunning(host: nil),
        storeEntries: [[String: Any]] = []
    ) async -> [SessionLivenessEvidence] {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sv-probe-\(UUID().uuidString.prefix(6))", isDirectory: true)
        if registryDirectoryExists {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (pid, fields) in registryEntries {
                if let data = try? JSONSerialization.data(withJSONObject: fields) {
                    try? data.write(to: dir.appendingPathComponent("\(pid).json"))
                }
            }
        }
        let storeDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sv-gui-\(UUID().uuidString.prefix(6))", isDirectory: true)
        if !storeEntries.isEmpty {
            // Real shape: <accountUuid>/<orgUuid>/local_*.json, two levels.
            let orgDir = storeDir
                .appendingPathComponent("account-1", isDirectory: true)
                .appendingPathComponent("org-1", isDirectory: true)
            try? FileManager.default.createDirectory(at: orgDir, withIntermediateDirectories: true)
            for (index, fields) in storeEntries.enumerated() {
                if let data = try? JSONSerialization.data(withJSONObject: fields) {
                    try? data.write(to: orgDir.appendingPathComponent("local_\(index).json"))
                }
            }
        }
        let registryReader = ClaudeSessionRegistryReader(directoryURL: dir)
        let guiReader = ClaudeCodeGUISessionStoreReader(directoryURL: storeDir)
        let detector = ClaudeReachabilityDetector(
            processDetector: ClaudeProcessDetector(runExecutable: { _, _ in
                livePIDs.map(String.init).joined(separator: "\n")
            }),
            appRunning: appRunning,
            registrySnapshot: { [registryReader] in registryReader.readEntries() },
            guiSnapshot: { [guiReader] in guiReader.readSessions() },
            processStartTime: processStartTime
        )
        let targets = (files ?? [probedSessionID: probedFileURL]).map { target in
            LivenessProbeTarget(sessionID: target.key, recordURL: target.value)
        }
        return await detector.probe(targets).map { result in
            SessionLivenessEvidence(sessionID: result.sessionID, liveness: result.liveness)
        }
    }

    @Test
    func registryHitWithLivePIDYieldsCliHold() async {
        let evidence = await verdicts(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis])],
            livePIDs: [5001])

        #expect(evidence == [SessionLivenessEvidence(
            sessionID: probedSessionID,
            liveness: .alive(cliIdentity(pid: 5001, launchTime: nil), reliability: .bestEffort))])
    }

    @Test
    func headlessEntrypointIsFilteredOut() async {
        let evidence = await verdicts(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "sdk-cli", "startedAt": Self.nowMillis])],
            livePIDs: [5001])

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func deadPIDEntryIsNotTrusted() async {
        // SIGKILL orphan entry: the file is there, but the process is no longer in the live set.
        let evidence = await verdicts(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis])],
            livePIDs: [])

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func pidReusedByYoungerProcessIsRejected() async {
        // The entry claims the session started 1h ago, the kernel says that PID only just started → the PID was reused, the orphan is not trusted.
        let claimedStart = Self.nowMillis - 3_600_000
        let evidence = await verdicts(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli", "startedAt": claimedStart])],
            livePIDs: [5001],
            processStartTime: { _ in Date(timeIntervalSince1970: 1_783_000_000) })

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func missingStartedAtReliesOnLivePIDSetOnly() async {
        let evidence = await verdicts(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli"])],
            livePIDs: [5001],
            processStartTime: { _ in Date(timeIntervalSince1970: 1_783_000_000) })

        #expect(evidence.first?.liveness
            == .alive(cliIdentity(pid: 5001, launchTime: Date(timeIntervalSince1970: 1_783_000_000)), reliability: .bestEffort))
    }

    @Test
    func unrelatedRegistryEntriesDoNotHoldSession() async {
        let evidence = await verdicts(
            registryEntries: [("5001", ["sessionId": "other-session", "entrypoint": "cli", "startedAt": Self.nowMillis])],
            livePIDs: [5001])

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    // MARK: GUI Code list path

    @Test
    func guiListMemberWhileDesktopRunningYieldsGuiHold() async {
        let host = AgentHostProcess(pid: 7001, launchTime: Date(timeIntervalSince1970: 1_783_000_000 - 120))
        let evidence = await verdicts(
            registryEntries: [],
            livePIDs: [],
            appRunning: StubAppRunning(host: host),
            storeEntries: [["cliSessionId": "session-1", "title": "t", "cwd": "/p", "isArchived": false]])

        #expect(evidence.first?.liveness == guiVerdict(host))
    }

    @Test
    func notInListWhileDesktopRunningYieldsAbsent() async {
        let host = AgentHostProcess(pid: 7001, launchTime: Date(timeIntervalSince1970: 1_783_000_000 - 120))
        let evidence = await verdicts(
            registryEntries: [],
            livePIDs: [],
            appRunning: StubAppRunning(host: host),
            storeEntries: [["cliSessionId": "other-session", "title": "t", "cwd": "/p", "isArchived": false]])

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func desktopClosedYieldsAbsentEvenWhenInList() async {
        // List exists ≠ GUI open: after the app quits, list membership does not make a session reachable.
        let evidence = await verdicts(
            registryEntries: [],
            livePIDs: [],
            appRunning: StubAppRunning(host: nil),
            storeEntries: [["cliSessionId": "session-1", "title": "t", "cwd": "/p", "isArchived": false]])

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func archivedListMemberIsNotReachable() async {
        let host = AgentHostProcess(pid: 7001, launchTime: Date(timeIntervalSince1970: 1_783_000_000 - 120))
        let evidence = await verdicts(
            registryEntries: [],
            livePIDs: [],
            appRunning: StubAppRunning(host: host),
            storeEntries: [["cliSessionId": "session-1", "title": "t", "cwd": "/p", "isArchived": true]])

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    // MARK: Dual evidence and narrowed silence

    @Test
    func registryHoldingWinsOverGuiList() async {
        // Both evidences hit at once: the registry holding takes priority (identity = the agent process executing that turn, so the
        // zombie-turn check is more accurate), GUI reachability serves as a fallback and is not emitted again.
        let host = AgentHostProcess(pid: 7001, launchTime: Date(timeIntervalSince1970: 1_783_000_000 - 120))
        let evidence = await verdicts(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis])],
            livePIDs: [5001],
            appRunning: StubAppRunning(host: host),
            storeEntries: [["cliSessionId": "session-1", "title": "t", "cwd": "/p", "isArchived": false]])

        #expect(evidence.first?.liveness == .alive(cliIdentity(pid: 5001, launchTime: nil), reliability: .bestEffort))
    }

    @Test(arguments: ["withGuiHost", "withoutGuiHost"])
    func unavailableRegistryNarrowsToGuiFactsAndFreezesTheRest(scenario: String) async {
        // Registry unavailable → the CLI channel is explicitly silent: sessions reachable via the GUI list still produce facts as usual
        // (a deterministic signal, decoupled from the registry), and the other sessions merge into frozen — neither
        // is judged neither present nor absent; a weak signal neither admits nor evicts. The host-less half of the narrowing: registry unavailable ∧
        // GUI not running → all sessions frozen.
        let hasGuiHost = scenario == "withGuiHost"
        let host = AgentHostProcess(pid: 7001, launchTime: Date(timeIntervalSince1970: 1_783_000_000 - 120))
        let guiSession = SessionID(product: .claudeCode, productSessionID: "gui")
        let cliSession = SessionID(product: .claudeCode, productSessionID: "cli")
        let evidence = await verdicts(
            files: hasGuiHost
                ? [
                    guiSession: URL(fileURLWithPath: "/tmp/gui.jsonl"),
                    cliSession: URL(fileURLWithPath: "/tmp/cli.jsonl"),
                ]
                : [cliSession: URL(fileURLWithPath: "/tmp/cli.jsonl")],
            registryEntries: [],
            livePIDs: [5001],
            registryDirectoryExists: false,
            appRunning: StubAppRunning(host: hasGuiHost ? host : nil),
            storeEntries: hasGuiHost
                ? [["cliSessionId": "gui", "title": "t", "cwd": "/p", "isArchived": false]]
                : [])

        if hasGuiHost {
            #expect(Set(evidence.map(\.sessionID)) == Set([guiSession, cliSession]))
            #expect(evidence.first { $0.sessionID == guiSession }?.liveness == guiVerdict(host))
            #expect(evidence.first { $0.sessionID == cliSession }?.liveness == .frozen)
        } else {
            #expect(evidence.count == 1)
            #expect(evidence.first?.liveness == .frozen)
        }
    }
}

/// Switchable stub for the desktop app running decision.
private struct StubAppRunning: AgentAppRunStateSource {
    let host: AgentHostProcess?
    func isRunning() async -> Bool { host != nil }
    func runningHostProcess() async -> AgentHostProcess? { host }
}
