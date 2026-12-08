import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// GUI store source (design/read-layer.md section "Unified read layer"): manifest snapshot stream + view signal stream. Cold-start batch, TTL re-projection
/// (idempotent repeated delivery = the carrier for consumers to re-evaluate gates), `lastFocusedAt` diff view events,
/// FSEvents file-event driving, transcript path derivation.
@Suite struct ClaudeGUISessionStoreOwnerTests {

    private let root: URL
    private let storeDir: URL
    private let projectsRoot: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-guisrc-\(UUID().uuidString.prefix(6))", isDirectory: true)
            .resolvingSymlinksInPath()
        storeDir = root.appendingPathComponent("gui-store", isDirectory: true)
        projectsRoot = root.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectsRoot, withIntermediateDirectories: true)
    }

    @discardableResult
    private func writeGuiEntry(
        cliSessionID: String,
        lastFocusedAt: Date? = nil,
        lastActivityAt: Date? = nil,
        isArchived: Bool = false,
        cwd: String = "/tmp/proj"
    ) throws -> URL {
        let orgDir = storeDir
            .appendingPathComponent("account-uuid", isDirectory: true)
            .appendingPathComponent("org-uuid", isDirectory: true)
        try FileManager.default.createDirectory(at: orgDir, withIntermediateDirectories: true)
        var entry: [String: Any] = [
            "sessionId": "local_\(cliSessionID)",
            "cliSessionId": cliSessionID,
            "title": "Session \(cliSessionID.prefix(4))",
            "cwd": cwd,
            "isArchived": isArchived,
        ]
        if let lastFocusedAt {
            entry["lastFocusedAt"] = lastFocusedAt.timeIntervalSince1970 * 1_000
        }
        if let lastActivityAt {
            entry["lastActivityAt"] = lastActivityAt.timeIntervalSince1970 * 1_000
        }
        let url = orgDir.appendingPathComponent("local_\(cliSessionID).json")
        try Data(try JSONSerialization.data(withJSONObject: entry)).write(to: url)
        return url
    }

    @Test
    func guiSnapshotReturnsFullSetWithTheReadOutcomeAfterColdStart() async throws {
        // Snapshot port (the read surface of liveness / anchors / jump): the full set of entries (including archived, filtered by
        // the consumer) with how the read ended; before cold-start reconciliation the read is `notRead`; a missing store reads `missing`.
        try writeGuiEntry(cliSessionID: "snap-1")
        try writeGuiEntry(cliSessionID: "snap-archived", isArchived: true)
        let source = ClaudeGUISessionStoreOwner(
            directoryURL: storeDir, projectsRootURL: projectsRoot)
        defer { Task { await source.shutdown() } }

        let before = await source.guiSnapshot()
        #expect(before == .notRead)

        await source.activate()
        let snapshot = await Self.waitUntilAvailable(source)
        #expect(snapshot.isRead)
        let keys = Set((snapshot.value ?? []).map(\.cliSessionID))
        #expect(keys == ["snap-1", "snap-archived"])

        // Store missing (directory missing).
        let missing = ClaudeGUISessionStoreOwner(
            directoryURL: root.appendingPathComponent("no-such-store"),
            projectsRootURL: projectsRoot)
        defer { Task { await missing.shutdown() } }
        await missing.activate()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await missing.guiSnapshot() == .missing)
    }

    @Test
    func guiFireSessionIDStripsLocalPrefixAndSkipsArchived() async throws {
        // jump fire reverse lookup:
        // GUI `sessionId` with the `local_` prefix stripped (the GUI's in-memory dedup key); archived / entry missing /
        // not reconciled → nil (the caller degrades to activating the app).
        try writeGuiEntry(cliSessionID: "fire-1")
        try writeGuiEntry(cliSessionID: "fire-archived", isArchived: true)
        let source = ClaudeGUISessionStoreOwner(
            directoryURL: storeDir, projectsRootURL: projectsRoot)
        defer { Task { await source.shutdown() } }
        #expect(await source.guiFireSessionID(forCliSessionID: "fire-1") == nil,
                "Snapshot is empty before cold-start reconciliation, honestly nil")

        await source.activate()
        _ = await Self.waitUntilAvailable(source)
        #expect(await source.guiFireSessionID(forCliSessionID: "fire-1") == "fire-1")
        #expect(await source.guiFireSessionID(forCliSessionID: "fire-archived") == nil)
        #expect(await source.guiFireSessionID(forCliSessionID: "missing") == nil)
    }

    @Test
    func unionOfRootsKeepsTheFirstEntryOfASessionAndIsReadWhenAnyRootIs() async throws {
        // The store forks by subscription form, so the roots are read as one list: a session that two roots list is taken from the
        // first root, and one read root makes the whole read (design/agents/claude.md "Perception"). With no root read, the first
        // state other than `missing` says why.
        let thirdPartyDir = root.appendingPathComponent("gui-store-3p", isDirectory: true)
        try FileManager.default.createDirectory(at: thirdPartyDir, withIntermediateDirectories: true)
        try writeGuiEntry(cliSessionID: "listed-in-both", lastActivityAt: Date().addingTimeInterval(-20))
        try writeGuiEntry(cliSessionID: "official-only", lastActivityAt: Date().addingTimeInterval(-10))
        try Self.writeEntry(in: thirdPartyDir, cliSessionID: "listed-in-both")
        try Self.writeEntry(in: thirdPartyDir, cliSessionID: "third-party-only")
        let lockedDir = root.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        let official = ClaudeGUISessionStoreOwner(directoryURL: storeDir, projectsRootURL: projectsRoot)
        let thirdParty = ClaudeGUISessionStoreOwner(directoryURL: thirdPartyDir, projectsRootURL: projectsRoot)
        let neverUsed = ClaudeGUISessionStoreOwner(
            directoryURL: root.appendingPathComponent("never-used", isDirectory: true), projectsRootURL: projectsRoot)
        let locked = ClaudeGUISessionStoreOwner(directoryURL: lockedDir, projectsRootURL: projectsRoot)
        defer {
            Task { await official.shutdown() }
            Task { await thirdParty.shutdown() }
            Task { await neverUsed.shutdown() }
            Task { await locked.shutdown() }
        }
        // A list directory that is there and cannot be listed.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDir.path) }
        await official.activate()
        await thirdParty.activate()
        await neverUsed.activate()
        await locked.activate()
        _ = await Self.waitUntilAvailable(official)
        _ = await Self.waitUntilAvailable(thirdParty)
        _ = await Self.waitUntilFirstRead(neverUsed)
        _ = await Self.waitUntilFirstRead(locked)

        let union = await ClaudeGUISessionStoreOwner.union(of: [official, thirdParty])
        #expect(union.isRead)
        let ids = (union.value ?? []).map(\.cliSessionID).sorted()
        #expect(ids == ["listed-in-both", "official-only", "third-party-only"])
        #expect(union.value?.first { $0.cliSessionID == "listed-in-both" }?.title == "Session list")

        let oneReadable = await ClaudeGUISessionStoreOwner.union(of: [neverUsed, thirdParty])
        #expect(oneReadable.isRead)
        #expect((oneReadable.value ?? []).map(\.cliSessionID).sorted() == ["listed-in-both", "third-party-only"])

        #expect(await ClaudeGUISessionStoreOwner.union(of: [neverUsed]) == .missing)
        let noneRead = await ClaudeGUISessionStoreOwner.union(of: [neverUsed, locked])
        guard case .unreadable = noneRead else {
            Issue.record("roots with one unreadable list and none read are unreadable, got \(noneRead)")
            return
        }
    }

    /// A list entry of another store root, the same shape as `writeGuiEntry` writes.
    private static func writeEntry(in store: URL, cliSessionID: String) throws {
        let orgDir = store.appendingPathComponent("account-uuid", isDirectory: true)
            .appendingPathComponent("org-uuid", isDirectory: true)
        try FileManager.default.createDirectory(at: orgDir, withIntermediateDirectories: true)
        let entry: [String: Any] = [
            "sessionId": "local_\(cliSessionID)", "cliSessionId": cliSessionID,
            "title": "Third-party \(cliSessionID.prefix(4))", "isArchived": false,
        ]
        try Data(try JSONSerialization.data(withJSONObject: entry))
            .write(to: orgDir.appendingPathComponent("local_\(cliSessionID).json"))
    }

    /// Wait for cold-start reconciliation to finish (the snapshot port is available).
    /// Wait for a read of the store (the snapshot port is `read`).
    private static func waitUntilAvailable(
        _ source: ClaudeGUISessionStoreOwner,
        timeout: TimeInterval = 3
    ) async -> AgentRead<[ClaudeCodeGUISessionEntry]> {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let snapshot = await source.guiSnapshot()
            if snapshot.isRead { return snapshot }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await source.guiSnapshot()
    }

    /// Wait for the first read of the store, whatever it ended in.
    private static func waitUntilFirstRead(
        _ source: ClaudeGUISessionStoreOwner,
        timeout: TimeInterval = 3
    ) async -> AgentRead<[ClaudeCodeGUISessionEntry]> {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let snapshot = await source.guiSnapshot()
            if snapshot != .notRead { return snapshot }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await source.guiSnapshot()
    }

    @Test
    func coldStartDeliversEntriesIncludingArchivedAndDerivesRecordPath() async throws {
        // Archiving is the only removal signal: entries including archived ones must be delivered (consumer filters).
        try writeGuiEntry(cliSessionID: "with-transcript")
        try writeGuiEntry(cliSessionID: "archived-one", isArchived: true)
        try writeGuiEntry(cliSessionID: "gui-only-one", cwd: "/nonexistent-dir")
        // The transcript exists only for the first session (cwd /tmp/proj → munge -tmp-proj).
        let dir = projectsRoot.appendingPathComponent("-tmp-proj", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(
            to: dir.appendingPathComponent("with-transcript.jsonl"))

        let source = ClaudeGUISessionStoreOwner(
            directoryURL: storeDir, projectsRootURL: projectsRoot)
        defer { Task { await source.shutdown() } }
        let entries = EntryRecorder()
        await entries.start(source: source)
        await source.activate()

        let got = await entries.waitFor(
            { $0.count >= 3 && $0.allSatisfy { entry in entry.lastActivityAt == nil } },
            timeout: 3)
        let snapshot = await entries.snapshot()
        #expect(got, "Cold start should deliver 3 entries, actual \(snapshot)")

        let byKey = Dictionary(
            await entries.snapshot().map { ($0.sessionID.productSessionID, $0) },
            uniquingKeysWith: { _, last in last })
        #expect(byKey["with-transcript"]?.recordPath
            == dir.appendingPathComponent("with-transcript.jsonl"))
        #expect(byKey["with-transcript"]?.isArchived == false)
        #expect(byKey["with-transcript"]?.title == "Session with")
        #expect(byKey["archived-one"]?.isArchived == true)
        #expect(byKey["gui-only-one"]?.recordPath == nil)   // no transcript → nil
    }

    @Test
    func viewedEmittedOnlyOnLastFocusedChange() async throws {
        // The first observation only builds a baseline; a change → a one-time event; a re-projection without change is not re-sent.
        let t0 = Date(timeIntervalSince1970: 1_790_000_000)
        try writeGuiEntry(cliSessionID: "focused-1", lastFocusedAt: t0)
        let source = ClaudeGUISessionStoreOwner(
            directoryURL: storeDir, projectsRootURL: projectsRoot)
        defer { Task { await source.shutdown() } }
        let viewed = ViewedRecorder()
        let entries = EntryRecorder()
        await viewed.start(source: source)
        await entries.start(source: source)

        await source.activate()
        #expect(await entries.waitFor({ !$0.isEmpty }, timeout: 3))
        #expect(await viewed.waitFor({ $0.isEmpty }, timeout: 1), "No events should be emitted during the baseline phase")

        let t1 = t0.addingTimeInterval(120)
        try writeGuiEntry(cliSessionID: "focused-1", lastFocusedAt: t1)
        await source.reconcile()

        #expect(await viewed.waitFor({ $0.count == 1 }, timeout: 3))
        let event = await viewed.snapshot().first
        #expect(event?.sessionID == SessionID(product: .claudeCode, productSessionID: "focused-1"))
        #expect(event?.viewedAt == t1)

        // Re-projection with an unchanged value: not re-sent.
        await source.reconcile()
        #expect(await viewed.waitFor({ $0.count == 1 }, timeout: 1))
    }

    @Test
    func ttlReconcileRedeliversUnchangedEntries() async throws {
        // Idempotent repeated delivery is by design: consumers use it to re-evaluate gates (a GUI opened later supplements discovery).
        try writeGuiEntry(cliSessionID: "stable-1")
        let source = ClaudeGUISessionStoreOwner(
            directoryURL: storeDir, projectsRootURL: projectsRoot)
        defer { Task { await source.shutdown() } }
        let entries = EntryRecorder()
        await entries.start(source: source)

        await source.activate()
        #expect(await entries.waitFor({ !$0.isEmpty }, timeout: 3))
        await entries.reset()

        await source.reconcile()
        #expect(await entries.waitFor({ !$0.isEmpty }, timeout: 3),
               "TTL reconciliation should re-project unchanged entries")
    }

    @Test
    func fseventsDeliversNewFilePromptly() async throws {
        // FSEvents real link (latency 0.5s + scheduling margin): a newly written local_*.json should
        // reach the manifest stream within seconds, without waiting for the TTL.
        let source = ClaudeGUISessionStoreOwner(
            directoryURL: storeDir, projectsRootURL: projectsRoot)
        defer { Task { await source.shutdown() } }
        let entries = EntryRecorder()
        await entries.start(source: source)
        await source.activate()

        try writeGuiEntry(cliSessionID: "fsevent-1")
        #expect(await entries.waitFor(
            { $0.contains { $0.sessionID.productSessionID == "fsevent-1" } },
            timeout: 5))
    }

    @Test
    func unavailableStoreDeliversNothing() async throws {
        let source = ClaudeGUISessionStoreOwner(
            directoryURL: root.appendingPathComponent("missing-store"),
            projectsRootURL: projectsRoot)
        defer { Task { await source.shutdown() } }
        let entries = EntryRecorder()
        await entries.start(source: source)
        await source.activate()
        await source.reconcile()

        #expect(await entries.waitFor({ $0.isEmpty }, timeout: 1))
    }

    // MARK: - Recorders (one consumer per stream)

    actor EntryRecorder {
        private var values: [SessionManifestEntry] = []
        private var pump: Task<Void, Never>?

        func start(source: ClaudeGUISessionStoreOwner) async {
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

        func reset() {
            values = []
        }

        /// Wait until the predicate holds or time out.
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

    actor ViewedRecorder {
        private var values: [SessionViewedEvent] = []
        private var pump: Task<Void, Never>?

        func start(source: ClaudeGUISessionStoreOwner) async {
            guard pump == nil else { return }
            let stream = source.viewed
            pump = Task { [weak self] in
                for await event in stream {
                    await self?.record(event)
                }
            }
        }

        private func record(_ event: SessionViewedEvent) {
            values.append(event)
        }

        func snapshot() -> [SessionViewedEvent] {
            values
        }

        func waitFor(
            _ predicate: @escaping ([SessionViewedEvent]) -> Bool,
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

    @Test
    func manifestCappedToNewestByActivity() async throws {
        // Manifest boundary: delivery truncates to the top-N by activity time descending (Domain constant) — the full disk set only passes through
        // at the instant of reading, and older entries outside the window do not enter the snapshot; truncation and the admission window share the same key.
        let base = Date(timeIntervalSince1970: 1_783_000_000)
        for index in 0..<(AgentMonitorConstants.manifestLimit + 2) {
            try writeGuiEntry(
                cliSessionID: String(format: "manifest-%02d", index),
                lastActivityAt: base.addingTimeInterval(TimeInterval(-index * 60)))
        }
        let source = ClaudeGUISessionStoreOwner(
            directoryURL: storeDir, projectsRootURL: projectsRoot)
        defer { Task { await source.shutdown() } }

        await source.activate()
        let snapshot = await Self.waitUntilAvailable(source)
        let entries = snapshot.value ?? []
        #expect(entries.count == AgentMonitorConstants.manifestLimit)
        let keys = Set(entries.map(\.cliSessionID))
        #expect(keys.contains("manifest-00"))  // the newest is in the manifest
        #expect(!keys.contains(String(format: "manifest-%02d", AgentMonitorConstants.manifestLimit + 1)))  // the oldest is truncated
    }

}
