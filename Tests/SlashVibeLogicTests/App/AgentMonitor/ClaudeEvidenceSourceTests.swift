import Foundation
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// `ClaudeEvidenceSource`: attribution connection of tracked sessions × the session registry + the GUI Code list.
/// Headless-entry filtering, PID liveness cross-validation, PID reuse defense; the GUI list path (desktop
/// app running ∧ list member) is decoupled from the registry path; registry unavailable narrows to "only produce GUI
/// facts, everything else omitted = silent". Lifecycle decisions (validity period, finalization, revival, zombie-turn death) live in the shared layer.
///
/// The two provider-specific assertions, holding-first and registry-unavailable letting only GUI through, are covered in this suite.
@Suite struct ClaudeEvidenceSourceTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)
    private let sessionID = SessionID(product: .claudeCode, productSessionID: "session-1")
    private let fileURL = URL(fileURLWithPath: "/tmp/proj/session-1.jsonl")

    @Test
    func registryHitWithLivePIDYieldsCliHold() async throws {
        let source = self.source(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis])],
            livePIDs: [5001])

        let evidence = await source.makeBatch()

        #expect(evidence == [SessionLivenessEvidence(
            sessionID: sessionID,
            liveness: .alive(cliIdentity(pid: 5001, launchTime: nil), reliability: .bestEffort))])
    }

    @Test
    func headlessEntrypointIsFilteredOut() async throws {
        let source = self.source(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "sdk-cli", "startedAt": Self.nowMillis])],
            livePIDs: [5001])

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func deadPIDEntryIsNotTrusted() async throws {
        // SIGKILL orphan entry: the file is there, but the process is no longer in the live set.
        let source = self.source(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis])],
            livePIDs: [])

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func pidReusedByYoungerProcessIsRejected() async throws {
        // The entry claims the session started 1h ago, the kernel says that PID only just started → the PID was reused, the orphan is not trusted.
        let claimedStart = Self.nowMillis - 3_600_000
        let source = self.source(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli", "startedAt": claimedStart])],
            livePIDs: [5001],
            processStartTime: { _ in self.now })

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func missingStartedAtReliesOnLivePIDSetOnly() async throws {
        let source = self.source(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli"])],
            livePIDs: [5001],
            processStartTime: { _ in self.now })

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .alive(cliIdentity(pid: 5001, launchTime: self.now), reliability: .bestEffort))
    }

    @Test
    func unrelatedRegistryEntriesDoNotHoldSession() async throws {
        let source = self.source(
            registryEntries: [("5001", ["sessionId": "other-session", "entrypoint": "cli", "startedAt": Self.nowMillis])],
            livePIDs: [5001])

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    // MARK: - GUI Code list path

    @Test
    func guiListMemberWhileDesktopRunningYieldsGuiHold() async throws {
        let host = AgentHostProcess(pid: 7001, launchTime: now.addingTimeInterval(-120))
        let source = self.source(
            registryEntries: [],
            livePIDs: [],
            appRunning: StubAppRunning(host: host),
            storeEntries: [["cliSessionId": "session-1", "title": "t", "cwd": "/p", "isArchived": false]])

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == guiVerdict(host))
    }

    @Test
    func notInListWhileDesktopRunningYieldsAbsent() async throws {
        let host = AgentHostProcess(pid: 7001, launchTime: now.addingTimeInterval(-120))
        let source = self.source(
            registryEntries: [],
            livePIDs: [],
            appRunning: StubAppRunning(host: host),
            storeEntries: [["cliSessionId": "other-session", "title": "t", "cwd": "/p", "isArchived": false]])

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func desktopClosedYieldsAbsentEvenWhenInList() async throws {
        // List exists ≠ GUI open: after the app quits, list membership does not make a session reachable.
        let source = self.source(
            registryEntries: [],
            livePIDs: [],
            appRunning: StubAppRunning(host: nil),
            storeEntries: [["cliSessionId": "session-1", "title": "t", "cwd": "/p", "isArchived": false]])

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    @Test
    func archivedListMemberIsNotReachable() async throws {
        let host = AgentHostProcess(pid: 7001, launchTime: now.addingTimeInterval(-120))
        let source = self.source(
            registryEntries: [],
            livePIDs: [],
            appRunning: StubAppRunning(host: host),
            storeEntries: [["cliSessionId": "session-1", "title": "t", "cwd": "/p", "isArchived": true]])

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .absent(.bestEffort))
    }

    // MARK: - Dual evidence and narrowed silence

    @Test
    func registryHoldingWinsOverGuiList() async throws {
        // Both evidences hit at once: the registry holding takes priority (identity = the agent process executing that turn, so the zombie-turn check is more accurate),
        // GUI reachability serves as a fallback and is not emitted again.
        let host = AgentHostProcess(pid: 7001, launchTime: now.addingTimeInterval(-120))
        let source = self.source(
            registryEntries: [("5001", ["sessionId": "session-1", "entrypoint": "cli", "startedAt": Self.nowMillis])],
            livePIDs: [5001],
            appRunning: StubAppRunning(host: host),
            storeEntries: [["cliSessionId": "session-1", "title": "t", "cwd": "/p", "isArchived": false]])

        let evidence = await source.makeBatch()

        #expect(evidence.first?.liveness == .alive(cliIdentity(pid: 5001, launchTime: nil), reliability: .bestEffort))
    }

    @Test(arguments: ["withGuiHost", "withoutGuiHost"])
    func unavailableRegistryNarrowsToGuiFactsAndFreezesTheRest(scenario: String) async throws {
        // Registry unavailable → the CLI channel is explicitly silent: sessions reachable via the GUI list still produce facts as usual
        // (a deterministic signal, decoupled from the registry), and the other sessions merge into frozen — neither
        // is judged neither present nor absent; a weak signal neither admits nor evicts. The host-less half of the narrowing: registry unavailable ∧
        // GUI not running → all sessions frozen.
        let hasGuiHost = scenario == "withGuiHost"
        let host = AgentHostProcess(pid: 7001, launchTime: now.addingTimeInterval(-120))
        let guiSession = SessionID(product: .claudeCode, productSessionID: "gui")
        let cliSession = SessionID(product: .claudeCode, productSessionID: "cli")
        let source = self.source(
            files: hasGuiHost
                ? [
                    guiSession: URL(fileURLWithPath: "/tmp/gui.jsonl"),
                    cliSession: URL(fileURLWithPath: "/tmp/cli.jsonl"),
                ]
                : nil,
            registryEntries: [],
            livePIDs: [5001],
            registryDirectoryExists: false,
            appRunning: StubAppRunning(host: hasGuiHost ? host : nil),
            storeEntries: hasGuiHost
                ? [["cliSessionId": "gui", "title": "t", "cwd": "/p", "isArchived": false]]
                : [])

        let evidence = await source.makeBatch()

        if hasGuiHost {
            #expect(Set(evidence.map(\.sessionID)) == Set([guiSession, cliSession]))
            #expect(evidence.first { $0.sessionID == guiSession }?.liveness == guiVerdict(host))
            #expect(evidence.first { $0.sessionID == cliSession }?.liveness == .frozen)
        } else {
            #expect(evidence.count == 1)
            #expect(evidence.first?.liveness == .frozen)
        }
    }

    // MARK: - Helpers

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


    private static var nowMillis: Double { 1_783_000_000_000 }

    private func source(
        files: [SessionID: URL]? = nil,
        registryEntries: [(pid: String, fields: [String: Any])],
        livePIDs: [Int32],
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { _ in nil },
        registryDirectoryExists: Bool = true,
        appRunning: StubAppRunning = StubAppRunning(host: nil),
        storeEntries: [[String: Any]] = []
    ) -> ClaudeEvidenceSource {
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
        // Registry / GUI store reads go through snapshot closures (production = the snapshot ports of the two manifest sources;
        // tests = the same batch of fixture readers wrapped, semantically equivalent).
        let registryReader = ClaudeSessionRegistryReader(directoryURL: dir)
        let guiReader = ClaudeCodeGUISessionStoreReader(directoryURL: storeDir)
        return ClaudeEvidenceSource(
            mapping: StubMapping(files: files ?? [sessionID: fileURL]),
            registrySnapshot: { [registryReader] in registryReader.readEntries() },
            guiSnapshot: { [guiReader] in
                let snapshot = guiReader.readSessions()
                return (snapshot.entries, snapshot.available)
            },
            appRunning: appRunning,
            livePIDs: { livePIDs },
            processStartTime: processStartTime
        )
    }
}

private struct StubMapping: RolloutSessionLocationSource {
    let files: [SessionID: URL]
    func mappedRolloutFiles() async -> [SessionID: URL] { files }
}

/// Switchable stub for the desktop app running decision.
private struct StubAppRunning: AgentAppRunStateSource {
    let host: AgentHostProcess?
    func isRunning() async -> Bool { host != nil }
    func runningHostProcess() async -> AgentHostProcess? { host }
}
