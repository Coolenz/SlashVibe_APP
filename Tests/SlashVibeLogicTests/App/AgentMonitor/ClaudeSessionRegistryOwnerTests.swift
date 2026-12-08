import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Registry source (design/read-layer.md, section "Unified read layer"): CLI runtime discovery. The hold verdict (interactive entry ∧ live pid ∧
/// same process instance) is completed inside the source; only live CLI sessions enter the manifest stream; recordPath is derived via cwd munge.
@Suite struct ClaudeSessionRegistryOwnerTests {

    private static let now = Date(timeIntervalSince1970: 1_783_000_000)

    private let root: URL
    private let sessionsDir: URL
    private let projectsRoot: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-regsrc-\(UUID().uuidString.prefix(6))", isDirectory: true)
            .resolvingSymlinksInPath()
        sessionsDir = root.appendingPathComponent("sessions", isDirectory: true)
        projectsRoot = root.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectsRoot, withIntermediateDirectories: true)
    }

    @discardableResult
    private func writeTranscript(name: String) throws -> URL {
        let dir = projectsRoot.appendingPathComponent("-tmp-proj", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(name).jsonl")
        try Data(#"{"type":"user"}"#.utf8).write(to: url)
        return url
    }

    private func writeEntry(
        pid: Int32,
        sessionID: String,
        entrypoint: String = "cli",
        startedAt: Date = ClaudeSessionRegistryOwnerTests.now,
        cwd: String = "/tmp/proj"
    ) throws {
        let entry: [String: Any] = [
            "pid": Int(pid),
            "sessionId": sessionID,
            "entrypoint": entrypoint,
            "startedAt": startedAt.timeIntervalSince1970 * 1_000,
            "cwd": cwd,
            "name": "Registry \(sessionID.prefix(4))",
        ]
        try Data(try JSONSerialization.data(withJSONObject: entry))
            .write(to: sessionsDir.appendingPathComponent("\(pid).json"))
    }

    @Test
    func heldInteractiveEntryDeliveredWithDerivedPath() async throws {
        let transcript = try writeTranscript(name: "held-1")
        try writeEntry(pid: 6001, sessionID: "held-1")

        // A fixed test pid may happen to be alive on this machine; without injecting a start time it would be judged pid reuse by the real process table.
        let source = ClaudeSessionRegistryOwner(
            directoryURL: sessionsDir,
            projectsRootURL: projectsRoot,
            livePIDs: { [6001] },
            processStartTime: { _ in nil })
        defer { Task { await source.shutdown() } }
        let recorder = RegistryEntryRecorder()
        await recorder.start(source: source)
        await source.activate()

        #expect(await recorder.waitFor({ !$0.isEmpty }, timeout: 3))
        let entry = await recorder.snapshot().first
        #expect(entry?.sessionID == SessionID(product: .claudeCode, productSessionID: "held-1"))
        #expect(entry?.recordPath == transcript)
        #expect(entry?.title == "Registry held")
        #expect(entry?.isArchived == false)
    }

    @Test
    func rawSnapshotReturnsUnfilteredEntriesWithAvailability() async throws {
        // Snapshot port (the read surface for liveness evidence / anchor back-inference): raw entries **not yet passed through
        // the hold verdict** (sdk-cli and dead-pid entries are given as usual; the consumer re-judges
        // with fresh livePIDs); before cold-start reconciliation / when the registry is unavailable, empty set + false (narrowing semantics are the same as
        // reading the disk directly).
        try writeEntry(pid: 6001, sessionID: "held-1")
        try writeEntry(pid: 6002, sessionID: "headless", entrypoint: "sdk-cli")
        try writeEntry(pid: 6003, sessionID: "dead-pid")
        let source = ClaudeSessionRegistryOwner(
            directoryURL: sessionsDir,
            projectsRootURL: projectsRoot,
            livePIDs: { [6001] })
        defer { Task { await source.shutdown() } }

        let before = await source.rawSnapshot()
        #expect(before == .notRead)

        await source.activate()
        let snapshot = await Self.waitUntilRawAvailable(source)
        // All three raw entries are present (hold filtering is left to the consumer) — compare with the manifest stream (which delivers only held-1).
        let ids = Set((snapshot.value ?? []).map(\.productSessionID))
        #expect(ids == ["held-1", "headless", "dead-pid"])

        // Registry missing (directory missing).
        let missing = ClaudeSessionRegistryOwner(
            directoryURL: root.appendingPathComponent("no-such-sessions"),
            projectsRootURL: projectsRoot,
            livePIDs: { [6001] })
        defer { Task { await missing.shutdown() } }
        await missing.activate()
        #expect(await Self.waitUntilFirstRead(missing) == .missing)
    }

    @Test
    func unreadableRegistryReachesTheSnapshotPort() async throws {
        // Entry files that exist and none parses: the snapshot port says `unreadable`, and nothing is delivered.
        try Data("{broken".utf8).write(to: sessionsDir.appendingPathComponent("1.json"))
        let source = ClaudeSessionRegistryOwner(
            directoryURL: sessionsDir,
            projectsRootURL: projectsRoot,
            livePIDs: { [6001] })
        defer { Task { await source.shutdown() } }

        await source.activate()
        let deadline = Date().addingTimeInterval(3)
        var read = await source.rawSnapshot()
        while read == .notRead, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
            read = await source.rawSnapshot()
        }
        guard case .unreadable(let reason) = read else {
            Issue.record("a registry whose entry files none parses reaches the snapshot port as unreadable, got \(read)")
            return
        }
        #expect(reason.contains("1 entry files"))
    }

    /// Wait for the first read of the registry, whatever it ended in.
    private static func waitUntilFirstRead(
        _ source: ClaudeSessionRegistryOwner,
        timeout: TimeInterval = 3
    ) async -> AgentRead<[ClaudeSessionRegistryEntry]> {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let snapshot = await source.rawSnapshot()
            if snapshot != .notRead { return snapshot }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await source.rawSnapshot()
    }

    /// Wait for cold-start reconciliation to complete (the snapshot port is read).
    private static func waitUntilRawAvailable(
        _ source: ClaudeSessionRegistryOwner,
        timeout: TimeInterval = 3
    ) async -> AgentRead<[ClaudeSessionRegistryEntry]> {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let snapshot = await source.rawSnapshot()
            if snapshot.isRead { return snapshot }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await source.rawSnapshot()
    }

    @Test
    func deadPidAndHeadlessAndGenerationMismatchAreFiltered() async throws {
        try writeTranscript(name: "dead-1")
        try writeTranscript(name: "headless-1")
        try writeTranscript(name: "reused-1")
        try writeEntry(pid: 6001, sessionID: "dead-1")
        try writeEntry(pid: 6002, sessionID: "headless-1", entrypoint: "sdk-cli")
        // startedAt is 1h earlier than kernel boot (>60s tolerance) → PID-reuse orphan, not trusted.
        try writeEntry(pid: 6003, sessionID: "reused-1", startedAt: Self.now.addingTimeInterval(-3_600))

        let source = ClaudeSessionRegistryOwner(
            directoryURL: sessionsDir,
            projectsRootURL: projectsRoot,
            // 6001 is dead (not in the live set); 6002 is alive but has a headless entry; 6003 is alive but the start time does not match (pid reuse).
            livePIDs: { [6002, 6003] },
            processStartTime: { pid in
                pid == 6003 ? Self.now.addingTimeInterval(-60) : nil
            })
        defer { Task { await source.shutdown() } }
        let recorder = RegistryEntryRecorder()
        await recorder.start(source: source)
        await source.activate()
        await source.reconcile()

        #expect(await recorder.waitFor({ $0.isEmpty }, timeout: 1),
               "dead pid / headless / pid-reuse entries should not enter the manifest")
    }

    @Test
    func entryWithoutTranscriptDeliversNilRecordPath() async throws {
        try writeEntry(pid: 6004, sessionID: "no-transcript")

        let source = ClaudeSessionRegistryOwner(
            directoryURL: sessionsDir,
            projectsRootURL: projectsRoot,
            livePIDs: { [6004] },
            processStartTime: { _ in nil })
        defer { Task { await source.shutdown() } }
        let recorder = RegistryEntryRecorder()
        await recorder.start(source: source)
        await source.activate()

        #expect(await recorder.waitFor({ !$0.isEmpty }, timeout: 3))
        let entry = await recorder.snapshot().first
        #expect(entry?.recordPath == nil)
    }

    // MARK: - read-path diagnostics (attribution + event-path degradation differential)

    /// FSEvents is removed from the picture (latency maxed out = event batches are not delivered within the test lifetime),
    /// so the driving path is fully controlled by the test. Except for the event-arrival and recovery cases, which must go through real events.
    private func makeSource(
        livePIDs: @escaping @Sendable () -> [Int32] = { [] },
        watcherLatency: TimeInterval = 3_600
    ) -> ClaudeSessionRegistryOwner {
        // Process start time injected as unknown: the fake pid used in the test may be occupied by a real process on this machine, and looking up the real start time would misjudge pid reuse.
        ClaudeSessionRegistryOwner(
            directoryURL: sessionsDir,
            projectsRootURL: projectsRoot,
            watcherLatency: watcherLatency,
            livePIDs: livePIDs,
            processStartTime: { _ in nil }
        )
    }

    private func waitFor(
        _ predicate: @escaping () async -> Bool,
        timeout: TimeInterval
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await predicate()
    }

    @Test
    func eventPathSuspicionNeedsConsecutiveChangedTicksAndQuietTicksDoNotSuspect() async throws {
        let source = makeSource(livePIDs: { [] })
        defer { Task { await source.shutdown() } }
        await source.activate()
        #expect(await waitFor({ await source.readDiagnostics.readCount >= 1 }, timeout: 3),
               "establish the cold-start baseline first")

        // Consecutive beats of registry silence (no change) do not constitute a verdict.
        await source.reconcile()
        await source.reconcile()
        await source.reconcile()
        #expect(await source.readDiagnostics.isEventPathSuspected == false,
                "Registry silence (no change) does not constitute a verdict")

        // Write once before each tick: the verdict semantics are "changes observed on two consecutive ticks yet zero events",
        // a quiescent registry does not constitute a verdict.
        try writeEntry(pid: 6104, sessionID: "quiet-1")
        await source.reconcile()
        #expect(await source.readDiagnostics.isEventPathSuspected == false,
                "the first tick only accumulates, no verdict")
        try writeEntry(pid: 6105, sessionID: "quiet-2")
        await source.reconcile()
        #expect(await source.readDiagnostics.isEventPathSuspected == true,
                "fingerprint changed on two consecutive ticks with zero events arriving → event path suspected degraded")
    }

    @Test
    func eventArrivalRecoversSuspectedEventPath() async throws {
        let source = makeSource(livePIDs: { [] }, watcherLatency: 0.5)
        defer { Task { await source.shutdown() } }
        await source.activate()
        #expect(await waitFor({ await source.readDiagnostics.readCount >= 1 }, timeout: 3))

        // Right after writing, reconcile manually for two ticks (synchronous, millisecond-level), creating the suspected state ahead of the first real event (≥0.5s
        // latency); each of the two ticks needs one write.
        try writeEntry(pid: 6105, sessionID: "recover-1")
        await source.reconcile()
        try writeEntry(pid: 6106, sessionID: "recover-2")
        await source.reconcile()
        #expect(await waitFor(
            { await source.readDiagnostics.isEventPathSuspected },
            timeout: 0.4),
               "manual reconciliation should create the suspected state before event delivery")

        #expect(await waitFor(
            {
                let diagnostics = await source.readDiagnostics
                return !diagnostics.isEventPathSuspected
                    && diagnostics.lastEventReceivedAt != nil
            },
            timeout: 5),
               "the suspected state should clear (recover) after a real event arrives")
    }

    // MARK: - Recorder

    actor RegistryEntryRecorder {
        private var values: [SessionManifestEntry] = []
        private var pump: Task<Void, Never>?

        func start(source: ClaudeSessionRegistryOwner) async {
            guard pump == nil else { return }
            let stream = await source.makeEntriesStream()
            pump = Task { [weak self] in
                for await entry in stream {
                    await self?.record(entry)
                }
            }
        }

        private func record(_ entry: SessionManifestEntry) {
            values.append(entry)
        }

        func snapshot() -> [SessionManifestEntry] {
            values
        }

        func waitFor(
            _ predicate: @escaping ([SessionManifestEntry]) -> Bool,
            timeout: TimeInterval
        ) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if predicate(values) { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return predicate(values)
        }
    }
}
