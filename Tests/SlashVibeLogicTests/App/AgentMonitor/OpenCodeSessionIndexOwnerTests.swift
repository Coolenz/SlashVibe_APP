import Foundation
import SlashVibeDeviceProtocols
import SQLite3
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Contract of the `session_v2` columns for `OpenCodeSessionIndexOwner` (the OpenCode session list source):
/// 2.2 delivers all columns normally; in the 2.0.x shape (no `time_busy`) the activity time falls back to `time_idle`; an optional column
/// that is missing only nulls the field; a missing required column (`id` / `parent_id`) ends the list stream as schema drift
///
@Suite struct OpenCodeSessionIndexOwnerTests {

    private static let baseMS = 1_783_000_000_000

    /// A single resident collector (AsyncStream has a single consumer: the whole test shares one consuming task),
    /// `takeNew` is equivalent to the recorder's settle semantics — take the increment after a quiet period.
    private final class EntryCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var _entries: [SessionManifestEntry] = []
        private var _finished = false
        private var task: Task<Void, Never>?

        /// Attach the consuming task (call after init: a closure capturing self needs all members initialized).
        func attach(_ source: OpenCodeSessionIndexOwner) {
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

        var finished: Bool {
            lock.lock(); defer { lock.unlock() }
            return _finished
        }

        /// After a quiet period, take all entries that have arrived (the increment).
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

    // MARK: - fixture

    /// Build a temporary `session_v2` database: `columns` are the table's column definitions, `inserts` are the insert statements after creation.
    private func makeDatabase(columns: String, inserts: [String] = []) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-opencode-index-\(UUID().uuidString)", isDirectory: false)
            .resolvingSymlinksInPath()
        var db: OpaquePointer?
        guard sqlite3_open_v2(
            url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil
        ) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw NSError(domain: "OpenCodeSessionIndexOwnerTests", code: 1)
        }
        defer { sqlite3_close(db) }
        try Self.exec(db, "CREATE TABLE session_v2 (\(columns));")
        for insert in inserts {
            try Self.exec(db, insert)
        }
        return url
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errorPointer) == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errorPointer)
            throw NSError(domain: "OpenCodeSessionIndexOwnerTests", code: 2, userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }
    }

    /// All-column shape (2.2): the column definitions correspond one to one with the list read surface.
    private static let fullColumns = """
    id TEXT PRIMARY KEY, parent_id TEXT, title TEXT, directory TEXT,
    time_busy INTEGER, time_idle INTEGER, time_archived INTEGER
    """

    @Test
    func fullSchemaDeliversTopLevelSessionsWithActivity() async throws {
        let base = Self.baseMS
        let url = try makeDatabase(columns: Self.fullColumns, inserts: [
            // busy < idle: the activity time takes idle.
            "INSERT INTO session_v2 (id, title, directory, time_busy, time_idle) VALUES ('ses-idle', 'Session A', '/tmp/a', \(base - 1_000), \(base));",
            // busy > idle: the activity time takes busy, sorted newest.
            "INSERT INTO session_v2 (id, title, directory, time_busy) VALUES ('ses-busy', 'Session B', '/tmp/b', \(base + 5_000));",
            // Child sessions are not delivered.
            "INSERT INTO session_v2 (id, parent_id, title) VALUES ('ses-child', 'ses-idle', 'Child session');",
            // Archived rows are delivered as usual (the archive bit is a removal signal, finished by ingress).
            "INSERT INTO session_v2 (id, title, time_archived) VALUES ('ses-arch', 'Archived', \(base - 10_000));",
            // A title of pure whitespace is delivered as untitled.
            "INSERT INTO session_v2 (id, title) VALUES ('ses-untitled', '   ');",
        ])

        let source = OpenCodeSessionIndexOwner(databaseURL: url)
        let collector = EntryCollector()
        collector.attach(source)
        await source.activate()

        let entries = await collector.takeNew()
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.sessionID.productSessionID, $0) })
        #expect(!collector.finished)  // the all-column stream does not end
        #expect(byID.count == 4)  // the child session is filtered
        #expect(byID["ses-idle"]?.title == "Session A")
        #expect(byID["ses-idle"]?.lastActivityAt?.timeIntervalSince1970 == TimeInterval(base) / 1_000)
        #expect(byID["ses-busy"]?.lastActivityAt?.timeIntervalSince1970 == TimeInterval(base + 5_000) / 1_000)
        #expect(byID["ses-arch"]?.isArchived == true)
        #expect(byID["ses-untitled"]?.title == nil)
        // Delivery order = activity time descending (newest first).
        #expect(entries.first?.sessionID.productSessionID == "ses-busy")
        await source.shutdown()
    }

    @Test
    func schemaWithoutTimeBusyFallsBackToIdleActivity() async throws {
        // 2.0.x shape: no `time_busy` column, the list is delivered as usual, and the activity time falls back to `time_idle`.
        let url = try makeDatabase(
            columns: "id TEXT PRIMARY KEY, parent_id TEXT, title TEXT, directory TEXT, time_idle INTEGER, time_archived INTEGER",
            inserts: [
                "INSERT INTO session_v2 (id, title, directory, time_idle) VALUES ('ses-a', 'A', '/tmp/a', \(Self.baseMS));",
            ])

        let source = OpenCodeSessionIndexOwner(databaseURL: url)
        let collector = EntryCollector()
        collector.attach(source)
        await source.activate()

        let entries = await collector.takeNew()
        #expect(!collector.finished)
        #expect(entries.count == 1)
        #expect(entries.first?.sessionID.productSessionID == "ses-a")
        #expect(entries.first?.title == "A")
        #expect(entries.first?.lastActivityAt?.timeIntervalSince1970 == TimeInterval(Self.baseMS) / 1_000)
        await source.shutdown()
    }

    @Test
    func missingOptionalTimeColumnsYieldEmptyActivity() async throws {
        // Both time columns missing: the entry is still delivered (other fields such as title are valid), and the activity value is empty —
        // the discovery side skips that session via `.skip` (the missing semantics of `OpenCodeSessionIngress.refresh()`).
        let url = try makeDatabase(
            columns: "id TEXT PRIMARY KEY, parent_id TEXT, title TEXT",
            inserts: [
                "INSERT INTO session_v2 (id, title) VALUES ('ses-a', 'A');",
            ])

        let source = OpenCodeSessionIndexOwner(databaseURL: url)
        let collector = EntryCollector()
        collector.attach(source)
        await source.activate()

        let entries = await collector.takeNew()
        #expect(!collector.finished)
        #expect(entries.count == 1)
        #expect(entries.first?.title == "A")
        #expect(entries.first?.lastActivityAt == nil)
        #expect(entries.first?.isArchived == false)
        await source.shutdown()
    }

    @Test
    func missingRequiredColumnsFinishStream() async throws {
        // Without `id` a session cannot be identified, and without `parent_id` a child session would be delivered as a top-level session —
        // both stop reading as schema drift: an explicit error (error log) + the list stream ends.
        let schemas: [(name: String, columns: String)] = [
            ("no-id", "parent_id TEXT, title TEXT"),
            ("no-parent-id", "id TEXT PRIMARY KEY, title TEXT"),
        ]
        for schema in schemas {
            let url = try makeDatabase(columns: schema.columns, inserts: [
                "INSERT INTO session_v2 (title) VALUES ('Row');",
            ])
            let source = OpenCodeSessionIndexOwner(databaseURL: url)
            let collector = EntryCollector()
            collector.attach(source)
            await source.activate()

            _ = await collector.takeNew()
            #expect(collector.finished, "\(schema.name): drift ends the list stream")
            await source.shutdown()
        }
    }
}
