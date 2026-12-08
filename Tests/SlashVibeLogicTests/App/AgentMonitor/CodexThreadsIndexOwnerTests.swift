import Foundation
import SlashVibeDeviceProtocols
import SQLite3
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// `CodexThreadsIndexOwner` (the threads persistent index source, design/read-layer.md section "Unified read layer"):
/// cold-start batch, TTL idempotent re-delivery, event-path diff, archived flag, child-thread filtering (subagent /
/// guardian_review; voice_chat is a user-initiated session and must be let through), explicit termination on schema drift,
/// stream survival on transient read failure, version parsing, row facts.
@Suite struct CodexThreadsIndexOwnerTests {

    private static let baseDate = Date(timeIntervalSince1970: 1_783_000_000)

    /// Single resident collector (AsyncStream has a single consumer: the whole test shares one consumer task),
    /// `takeNew` is equivalent to the recorder's settle semantics — take the increment after a continuous quiet period.
    private final class EntryCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var _entries: [SessionManifestEntry] = []
        private var _finished = false
        private var task: Task<Void, Never>?

        /// Attach the consumer task (call after init: the closure captures self, which needs full initialization).
        func attach(_ source: CodexThreadsIndexOwner) {
            lock.lock()
            defer { lock.unlock() }
            guard task == nil else { return }
            task = Task { [weak self, source] in
                for await entry in await source.makeEntriesStream() {
                    self?.append(entry)
                }
                self?.markFinished()
            }
        }

        // All lock sections are extracted into synchronous methods (NSLock is forbidden in async contexts).
        private func append(_ entry: SessionManifestEntry) {
            lock.lock()
            _entries.append(entry)
            lock.unlock()
        }

        private func markFinished() {
            lock.lock()
            _finished = true
            lock.unlock()
        }

        private var finishedSync: Bool {
            lock.lock(); defer { lock.unlock() }
            return _finished
        }

        var finished: Bool { finishedSync }

        /// Wait for the first batch of entries to arrive or the stream to terminate (a timeout yields — empty-db / drift paths are asserted by the caller).
        func waitForArrival(timeout: TimeInterval) async {
            let deadline = Date().addingTimeInterval(timeout)
            // wait-exempt: a bounded wait that must not fail: nothing arriving is an outcome the caller asserts.
            while Date() < deadline {
                if finished || countSync > 0 { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        /// Take all arrived entries (the increment) after a continuous quiet period.
        func takeNew(quietMilliseconds: Int = 150) async -> [SessionManifestEntry] {
            var last = -1
            // wait-exempt: a reader over a quiet period: the entries once none has arrived for `quietMilliseconds`.
            while countSync != last {
                last = countSync
                try? await Task.sleep(for: .milliseconds(quietMilliseconds))
            }
            return takeAllSync()
        }

        private var countSync: Int {
            lock.lock(); defer { lock.unlock() }
            return _entries.count
        }

        private func takeAllSync() -> [SessionManifestEntry] {
            lock.lock()
            let taken = _entries
            _entries = []
            lock.unlock()
            return taken
        }
    }

    private func makeCollector(_ source: CodexThreadsIndexOwner) async -> EntryCollector {
        let collector = EntryCollector()
        collector.attach(source)
        // Wait for the first batch to arrive (not taken — the cold-start batch is left for the caller to assert); the drift / empty-db paths wait for the timeout.
        await collector.waitForArrival(timeout: 1.5)
        return collector
    }

    private func makeDirs() throws -> CodexReadLayerFixtureDirs {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-codex-threads-src-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let dirs = CodexReadLayerFixtureDirs(
            codexHome: root.appendingPathComponent("codex-home", isDirectory: true),
            sessionsDir: root.appendingPathComponent("sessions", isDirectory: true)
        )
        for dir in [dirs.codexHome, dirs.sessionsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dirs
    }

    @Test
    func manifestCappedToNewestRows() async throws {
        // top-N list: only deliver the deliveredRowsLimit rows with the latest recency_at_ms —
        // the discovery window only needs the latest few rows; older history rows do not enter the stream or the cache.
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        let total = CodexThreadsIndexOwner.deliveredRowsLimit + 2
        for index in 0..<total {
            try CodexReadLayerWorld.insertThread(
                dirs: dirs, id: "thread-\(index)",
                rolloutPath: "/tmp/\(index).jsonl",
                recencyAt: Self.baseDate.addingTimeInterval(TimeInterval(-index)))
        }

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)

        let entries = await collector.takeNew()
        #expect(entries.count == CodexThreadsIndexOwner.deliveredRowsLimit)
        let delivered = Set(entries.map { $0.sessionID.productSessionID })
        #expect(delivered.contains("thread-0"))  // newest is in the stream
        #expect(!delivered.contains("thread-\(total - 1)"))  // the oldest row is truncated
        await source.shutdown()
    }

    @Test
    func coldStartDeliversUnarchivedAndFiltersChildThreads() async throws {
        // The threads table is delivered in full (including archived rows — the archived flag is the removal signal); child-thread rows are not delivered
        // (subagent / guardian_review); voice_chat is a user-initiated session and must be let through.
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        let rollout = dirs.sessionsDir.appendingPathComponent("a.jsonl")
        try Data().write(to: rollout)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-a", rolloutPath: rollout.path,
            title: "fallback a", name: "Display Name A",
            recencyAt: Self.baseDate, threadSource: "user")
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-b", rolloutPath: "/tmp/b.jsonl",
            title: "  Plain   Title  ", name: "  ",
            recencyAt: Self.baseDate.addingTimeInterval(-10), threadSource: nil)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-sub", rolloutPath: "/tmp/sub.jsonl",
            recencyAt: Self.baseDate, threadSource: "subagent")
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-guardian", rolloutPath: "/tmp/guardian.jsonl",
            title: "Guardian review", recencyAt: Self.baseDate.addingTimeInterval(-6),
            threadSource: "guardian_review")
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-voice", rolloutPath: "/tmp/voice.jsonl",
            title: "Voice session", recencyAt: Self.baseDate.addingTimeInterval(-5),
            threadSource: "voice_chat")
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-archived", rolloutPath: "/tmp/arch.jsonl",
            archived: true, recencyAt: Self.baseDate.addingTimeInterval(-100))

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)

        #expect(!collector.finished)  // the stream does not terminate on the normal path
        let entries = await collector.takeNew()
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.sessionID.productSessionID, $0) })
        #expect(byID.count == 4)  // subagent and guardian_review are filtered
        #expect(byID["thread-a"]?.title == "Display Name A")
        #expect(byID["thread-a"]?.isArchived == false)
        #expect(byID["thread-a"]?.recordPath == rollout)
        // A fully blank name falls back to title, and whitespace is collapsed.
        #expect(byID["thread-b"]?.title == "Plain Title")
        #expect(byID["thread-voice"] != nil)  // user-initiated session is let through
        #expect(byID["thread-archived"]?.isArchived == true)
        // Delivery order = activity time descending (newest first, the ordering contract of the live cap).
        #expect(entries.first?.sessionID.productSessionID == "thread-a")

        let facts = await source.threadFacts(forThreadID: "thread-a")
        #expect(facts?.cwd == "/tmp/workspace")
        #expect(facts?.createdAt == Self.baseDate)
        await source.shutdown()
    }

    @Test
    func ttlReconcileRedeliversUnchangedEntries() async throws {
        // TTL reconciliation idempotently re-delivers all entries — the carrier for re-evaluating the gate when the GUI opens later.
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-a", rolloutPath: "/tmp/a.jsonl",
            recencyAt: Self.baseDate)

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)
        _ = await collector.takeNew()

        await source.reconcile()
        let ttl = await collector.takeNew()
        #expect(ttl.count == 1)  // re-delivered even when unchanged
        await source.shutdown()
    }

    @Test
    func rolloutNotOnDiskReachesTheManifestWithoutARecordPath() async throws {
        // Codex compresses an idle rollout to `<rollout>.jsonl.zst` and keeps the `.jsonl` path in the threads table. A thread whose file
        // is not on disk is delivered without a record path, so nothing tails it and nothing counts its lines on every redelivery.
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        let rollout = dirs.sessionsDir.appendingPathComponent("a.jsonl")
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-a", rolloutPath: rollout.path,
            recencyAt: Self.baseDate)
        try Data().write(to: URL(fileURLWithPath: rollout.path + ".zst"))

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)
        #expect(await collector.takeNew().first?.recordPath == nil)

        try Data("{\"type\":\"task_started\"}\n".utf8).write(to: rollout)
        await source.reconcile()
        #expect(await collector.takeNew().first?.recordPath == rollout)
        await source.shutdown()
    }

    @Test
    func fileChangeDeliversOnlyChangedEntry() async throws {
        // Event path (real FSEvents chain): a db file change triggers a re-read and only changed entries are delivered.
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-a", rolloutPath: "/tmp/a.jsonl",
            name: "Old Name", recencyAt: Self.baseDate)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-b", rolloutPath: "/tmp/b.jsonl",
            name: "B", recencyAt: Self.baseDate.addingTimeInterval(-10))

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)
        #expect(await collector.takeNew().count == 2)

        try CodexReadLayerWorld.execSQL(
            dirs: dirs,
            "UPDATE threads SET name = 'New Name' WHERE id = 'thread-a';")
        let changed = await collector.takeNew(quietMilliseconds: 1_200)  // FSEvents chain
        #expect(changed.count == 1)
        #expect(changed.first?.title == "New Name")
        await source.shutdown()
    }

    @Test
    func archivedFlipIsDeliveredAsRemovalSignal() async throws {
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-a", rolloutPath: "/tmp/a.jsonl",
            recencyAt: Self.baseDate)

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)
        _ = await collector.takeNew()

        try CodexReadLayerWorld.execSQL(
            dirs: dirs, "UPDATE threads SET archived = 1 WHERE id = 'thread-a';")
        let changed = await collector.takeNew(quietMilliseconds: 1_200)  // FSEvents chain
        #expect(changed.count == 1)
        #expect(changed.first?.isArchived == true)
        await source.shutdown()
    }

    @Test
    func schemaDriftFinishesStreamWithNoEntries() async throws {
        // A missing dependent column = drift: report explicitly (error log) + terminate the manifest stream, no silent degradation.
        let dirs = try makeDirs()
        // Build the threads table but lack rollout_path.
        let url = dirs.codexHome.appendingPathComponent("state_5.sqlite", isDirectory: false)
        var db: OpaquePointer?
        sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        defer { sqlite3_close(db) }
        var err: UnsafeMutablePointer<CChar>?
        sqlite3_exec(db, """
        CREATE TABLE threads (
            id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', name TEXT, cwd TEXT NOT NULL,
            archived INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL,
            updated_at_ms INTEGER, created_at INTEGER NOT NULL, source TEXT NOT NULL,
            originator TEXT, thread_source TEXT
        );
        """, nil, nil, &err)
        sqlite3_free(err)

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)
        #expect(await collector.takeNew().isEmpty)
        #expect(collector.finished)  // stream termination = drift is explicitly visible
    }

    @Test
    func transientOpenFailureKeepsStreamAliveAndRecovers() async throws {
        // Unable to open the db = transient read failure (the column-directory→open race shape when an upgrade swaps the db: state_5.sqlite
        // is a directory): that round is skipped and the stream does not terminate; once the real db is in place the next tick reconciles and delivery resumes.
        let dirs = try makeDirs()
        let badURL = dirs.codexHome.appendingPathComponent("state_5.sqlite", isDirectory: true)
        try FileManager.default.createDirectory(at: badURL, withIntermediateDirectories: false)

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)
        #expect(await collector.takeNew().isEmpty)
        #expect(!collector.finished)  // a transient failure does not terminate the stream

        try FileManager.default.removeItem(at: badURL)
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-a", rolloutPath: "/tmp/a.jsonl",
            recencyAt: Self.baseDate)
        await source.reconcile()
        let entries = await collector.takeNew()
        let ids = Set(entries.map(\.sessionID.productSessionID))
        #expect(ids == ["thread-a"])
        await source.shutdown()
    }

    @Test
    func versionResolutionPicksHighestStateDatabase() async throws {
        // After Codex upgrades and swaps the db file (state_6), automatically follow the highest version.
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs, version: 5)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "old-thread", rolloutPath: "/tmp/old.jsonl",
            recencyAt: Self.baseDate)
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs, version: 6)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "new-thread", rolloutPath: "/tmp/new.jsonl",
            recencyAt: Self.baseDate)

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)
        let entries = await collector.takeNew()
        #expect(entries.map { $0.sessionID.productSessionID } == ["new-thread"])
        await source.shutdown()
    }

    // MARK: - Subscription stream shape guard (AsyncStream single-consumer semantics)

    @Test
    func multiConsumerSubscriptionEachReceivesEveryEntry() async throws {
        // Fan-out guard: two independent subscriptions from the same source (the consumption shape of ingress + derived tracker),
        // each receives all deliveries — with two consumers on a single stream, entries would be split between the loops.
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-a", rolloutPath: "/tmp/a.jsonl",
            recencyAt: Self.baseDate)

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        let collectorA = EntryCollector()
        collectorA.attach(source)
        let collectorB = EntryCollector()
        collectorB.attach(source)
        await source.activate()

        let coldStartA = await collectorA.takeNew()
        let coldStartB = await collectorB.takeNew()
        #expect(coldStartA.map { $0.sessionID.productSessionID } == ["thread-a"])
        #expect(coldStartB.map { $0.sessionID.productSessionID } == ["thread-a"])

        try CodexReadLayerWorld.execSQL(
            dirs: dirs,
            "UPDATE threads SET name = 'Renamed' WHERE id = 'thread-a';")
        let changedA = await collectorA.takeNew(quietMilliseconds: 1_200)  // FSEvents chain
        let changedB = await collectorB.takeNew()
        #expect(changedA.first?.title == "Renamed")
        #expect(changedB.first?.title == "Renamed")
        await source.shutdown()
    }

    @Test
    func deactivateActivateCycleKeepsDeliveringToSubscribers() async throws {
        // Gate-deactivation guard (logout → re-login): after deactivate cancels the event consumer task, activate
        // re-subscribes to FSEvents, and later changes still reach the existing subscribers as usual — if the event stream burned out, no entries
        // would ever be received after re-login.
        let dirs = try makeDirs()
        _ = try CodexReadLayerWorld.makeDatabase(dirs: dirs)
        try CodexReadLayerWorld.insertThread(
            dirs: dirs, id: "thread-a", rolloutPath: "/tmp/a.jsonl",
            recencyAt: Self.baseDate)

        let source = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome, watcherLatency: 0.05)
        await source.activate()
        let collector = await makeCollector(source)
        _ = await collector.takeNew()

        await source.deactivate()
        await source.activate()
        try CodexReadLayerWorld.execSQL(
            dirs: dirs,
            "UPDATE threads SET name = 'After re-login' WHERE id = 'thread-a';")
        let changed = await collector.takeNew(quietMilliseconds: 1_200)  // FSEvents chain
        #expect(changed.first?.title == "After re-login")
        await source.shutdown()
    }
}
