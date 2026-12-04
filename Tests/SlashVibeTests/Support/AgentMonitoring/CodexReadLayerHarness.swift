import Foundation
import SlashVibeDeviceProtocols
import SQLite3
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// Shared assembly of the Codex read-layer test world (design/read-layer.md section "Unified read layer").
///
/// Isomorphic to the production path: a real threads persistent index source (a temp `~/.codex`-shaped directory, FSEvents
/// active) + a real tail pool + real ingress (consuming the manifest stream). Driving is done directly by tests, corresponding to the production
/// engine cadence:
/// - `drainBatches()` = waits for the pipeline to drain, then takes all observation batches (including cold-start discovery);
/// - `reconcileThreads()` = the engine's 10s TTL reconciliation (re-injects all entries = carrier for gate re-evaluation);
/// - `tickTails()` = the engine's 3s tail read;
/// - `evictStale(now:)` = the engine's 10s over-age eviction.
///
/// fixture directory conventions (consistent with real path shapes):
/// - `codexHome`: `state_5.sqlite` goes directly at the root (rollout_path is written as an absolute path).
/// - `sessionsDir`: `rollout-*.jsonl` (rollout file names look like
///   `rollout-<ts>-<threadID>.jsonl`, with a run suffix simulating resume continuation).
struct CodexReadLayerFixtureDirs: Sendable {
    let codexHome: URL
    let sessionsDir: URL
}

final class CodexReadLayerWorld: @unchecked Sendable {

    let dirs: CodexReadLayerFixtureDirs
    let threadsSource: CodexThreadsIndexOwner
    let tailPool: FileTailPool
    let ingress: CodexRolloutIngress
    let recorder: ClaudeIngressBatchRecorder
    /// Mutable clock (for time advancement such as over-age eviction).
    let clockBox: ClockBox
    private let pump: Task<Void, Never>

    /// Assembly order matches the production Runtime (assembly-order invariant, design/mechanisms.md "Startup, pause and exit"): the ingress consumer starts first, the source
    /// starts afterwards (cold-start batches enter the buffer without loss).
    static func make(
        appRunning: any AgentAppRunStateSource,
        cliWindowDetector: CodexCLIWindowDetector = CodexCLIWindowDetector(runShell: { _, _ in nil }),
        clockBox: ClockBox = ClockBox(),
        prepare: (CodexReadLayerFixtureDirs) throws -> Void = { _ in }
    ) async throws -> CodexReadLayerWorld {
        let unique = UUID().uuidString.prefix(6)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-codex-readlayer-\(unique)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dirs = CodexReadLayerFixtureDirs(
            codexHome: root.appendingPathComponent("codex-home", isDirectory: true),
            sessionsDir: root.appendingPathComponent("sessions", isDirectory: true)
        )
        for dir in [dirs.codexHome, dirs.sessionsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // By default state_5 is created (prepare only inserts rows; a test that needs to build its own schema has no entry point before this call --
        // version/drift scenarios construct the source directly in dedicated suites and do not go through world).
        let hasDatabase = ((try? FileManager.default.contentsOfDirectory(atPath: dirs.codexHome.path)) ?? [])
            .contains { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
        if !hasDatabase {
            _ = try makeDatabase(dirs: dirs)
        }
        try prepare(dirs)

        let threadsSource = CodexThreadsIndexOwner(codexHomeURL: dirs.codexHome)
        let tailPool = FileTailPool()
        let ingress = CodexRolloutIngress(
            threadsIndex: threadsSource,
            tailPool: tailPool,
            rootURL: dirs.sessionsDir,
            appRunning: appRunning,
            cliWindowDetector: cliWindowDetector,
            clock: { [clockBox] in clockBox.now }
        )
        await ingress.activate()
        await threadsSource.activate()

        let recorder = ClaudeIngressBatchRecorder()
        let pump = Task {
            let stream = await ingress.batches
            for await batch in stream {
                await recorder.record(batch)
            }
        }
        return CodexReadLayerWorld(
            dirs: dirs,
            threadsSource: threadsSource,
            tailPool: tailPool,
            ingress: ingress,
            recorder: recorder,
            clockBox: clockBox,
            pump: pump
        )
    }

    private init(
        dirs: CodexReadLayerFixtureDirs,
        threadsSource: CodexThreadsIndexOwner,
        tailPool: FileTailPool,
        ingress: CodexRolloutIngress,
        recorder: ClaudeIngressBatchRecorder,
        clockBox: ClockBox,
        pump: Task<Void, Never>
    ) {
        self.dirs = dirs
        self.threadsSource = threadsSource
        self.tailPool = tailPool
        self.ingress = ingress
        self.recorder = recorder
        self.clockBox = clockBox
        self.pump = pump
    }

    // MARK: - Driving surface (corresponds to production engine cadence)

    /// Directly drives the threads index source TTL reconciliation (re-injects all entries).
    func reconcileThreads() async {
        await threadsSource.reconcile()
    }

    /// Directly drives one tail pool read round (engine 3s).
    func tickTails() {
        tailPool.tick()
    }

    /// Directly drives over-age eviction (engine 10s).
    func evictStale(now: Date) async {
        await ingress.evictStaleSessions(now: now)
    }

    /// Waits for the pipeline to drain, then takes all observation batches.
    func drainBatches() async -> [[AgentObservation]] {
        await recorder.settle()
        return await recorder.takeAll()
    }

    /// After draining, takes the flat observation list.
    func flatBatches() async -> [AgentObservation] {
        await drainBatches().flatMap { $0 }
    }

    /// Test teardown: terminates streams and FSEvents (fire-and-forget, used in defer).
    func teardown() async {
        pump.cancel()
        await ingress.shutdown()
        await threadsSource.shutdown()
    }

    // MARK: - fixture conveniences

    /// Creates the threads table (full dependency columns; minimal schema for tests only).
    static func makeDatabase(dirs: CodexReadLayerFixtureDirs, version: Int = 5) throws -> URL {
        let url = dirs.codexHome.appendingPathComponent("state_\(version).sqlite", isDirectory: false)
        let db = try openDatabase(url)
        defer { sqlite3_close(db) }
        try exec(db, """
        CREATE TABLE threads (
            id TEXT PRIMARY KEY,
            rollout_path TEXT NOT NULL,
            title TEXT NOT NULL DEFAULT '',
            name TEXT,
            cwd TEXT NOT NULL,
            archived INTEGER NOT NULL DEFAULT 0,
            updated_at INTEGER NOT NULL,
            updated_at_ms INTEGER,
            recency_at INTEGER NOT NULL DEFAULT 0,
            recency_at_ms INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            source TEXT NOT NULL,
            originator TEXT,
            thread_source TEXT
        );
        """)
        return url
    }

    /// Inserts a thread row (`recencyAt` is the activity criterion column; updated_at is stored with the same value --
    /// the "thread loaded" shape (updated_at pushed newer while recency stays in place) is constructed by the test with
    /// an explicit `execSQL` UPDATE updated_at).
    static func insertThread(
        dirs: CodexReadLayerFixtureDirs,
        id: String,
        rolloutPath: String,
        title: String = "",
        name: String? = nil,
        cwd: String = "/tmp/workspace",
        archived: Bool = false,
        recencyAt: Date,
        createdAt: Date? = nil,
        threadSource: String? = nil,
        originator: String? = nil
    ) throws {
        let url = latestDatabaseURL(dirs: dirs)
        let db = try openDatabase(url)
        defer { sqlite3_close(db) }
        try exec(db, """
        INSERT INTO threads (id, rollout_path, title, name, cwd, archived, updated_at, updated_at_ms, recency_at, recency_at_ms, created_at, source, originator, thread_source)
        VALUES ('\(id)', '\(rolloutPath)', '\(title)', \(name.map { "'\($0)'" } ?? "NULL"), '\(cwd)', \(archived ? 1 : 0), \(Int(recencyAt.timeIntervalSince1970)), \(Int(recencyAt.timeIntervalSince1970 * 1000)), \(Int(recencyAt.timeIntervalSince1970)), \(Int(recencyAt.timeIntervalSince1970 * 1000)), \(Int((createdAt ?? recencyAt).timeIntervalSince1970)), 'vscode', \(originator.map { "'\($0)'" } ?? "NULL"), \(threadSource.map { "'\($0)'" } ?? "NULL"));
        """)
    }

    /// Executes SQL directly (UPDATE / DELETE to create differentials).
    static func execSQL(dirs: CodexReadLayerFixtureDirs, _ sql: String) throws {
        let url = latestDatabaseURL(dirs: dirs)
        let db = try openDatabase(url)
        defer { sqlite3_close(db) }
        try exec(db, sql)
    }

    /// Writes a rollout file (meta line + task_started line; `runSuffix` simulates the new file
    /// `<threadID>_<run>.jsonl` of a resume continuation). `lineTime` controls the in-line timestamp -- used only as
    /// the content time of parser replay; the activity criterion reads the recency column of the threads row and is unrelated to
    /// the in-line time. Returns the file URL.
    @discardableResult
    static func writeRollout(
        dirs: CodexReadLayerFixtureDirs,
        threadID: String,
        runSuffix: String? = nil,
        extraLines: [String] = [],
        modifiedAt: Date? = nil,
        lineTime: Date? = nil
    ) throws -> URL {
        let ts: (Int) -> String
        if let lineTime {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            ts = { formatter.string(from: lineTime.addingTimeInterval(TimeInterval($0))) }
        } else {
            ts = { "2026-09-30T04:00:0\($0).000Z" }
        }
        let suffix = runSuffix.map { "_\($0)" } ?? ""
        let fileName = "rollout-2026-09-30T12-00-00-\(threadID)\(suffix).jsonl"
        let url = dirs.sessionsDir.appendingPathComponent(fileName, isDirectory: false)
        let metaLine = """
        {"timestamp":"\(ts(0))","type":"session_meta","payload":{"session_id":"\(threadID)","id":"\(threadID)","cwd":"/tmp/workspace"}}
        """
        let taskLine = """
        {"timestamp":"\(ts(1))","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-\(threadID)"}}
        """
        var lines = [metaLine, taskLine] + extraLines
        lines.append("""
        {"timestamp":"\(ts(2))","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"turn-\(threadID)"}}
        """)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        if let modifiedAt {
            try FileManager.default.setAttributes(
                [.modificationDate: modifiedAt], ofItemAtPath: url.path)
        }
        return url
    }

    /// Builds a CLI window detector: lsof returns a single PID holding the specified rollout + TTY, and ps returns the TTY for that
    /// PID (isCliWindow = true). When `heldRolloutPath == nil` nothing is held.
    static func makeDetector(heldRolloutPath: String?, pid: pid_t = 42, tty: String = "ttys000") -> CodexCLIWindowDetector {
        let lsofOutput: String = {
            guard let path = heldRolloutPath else { return "" }
            return """
            p\(pid)
            f0
            n/dev/\(tty)
            f1
            n\(path)
            """
        }()
        return CodexCLIWindowDetector(runShell: { executable, _ in
            if executable.path == "/usr/sbin/lsof" {
                return lsofOutput.isEmpty ? nil : lsofOutput
            }
            if executable.path == "/bin/ps" {
                return "\(tty)\n"
            }
            return nil
        })
    }

    // MARK: - sqlite conveniences

    private static func latestDatabaseURL(dirs: CodexReadLayerFixtureDirs) -> URL {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dirs.codexHome.path)) ?? []
        let versioned = names.compactMap { name -> (Int, String)? in
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                  let v = Int(name.dropFirst("state_".count).dropLast(".sqlite".count)) else {
                return nil
            }
            return (v, name)
        }
        let name = versioned.max(by: { $0.0 < $1.0 })?.1 ?? "state_5.sqlite"
        return dirs.codexHome.appendingPathComponent(name, isDirectory: false)
    }

    private static func openDatabase(_ url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw NSError(domain: "CodexReadLayerHarness", code: 1)
        }
        // Fixture writes (insertThread/execSQL) and FSEvents reads of the object-under-test owner's live connection
        // access the same database file concurrently; lock conflicts must wait for the read to release, and must not immediately throw "database is locked".
        sqlite3_busy_timeout(db, 2_000)
        return db
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errorPointer) == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errorPointer)
            throw NSError(domain: "CodexReadLayerHarness", code: 2, userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }
    }
}

/// Mutable clock box (for tests advancing time; `@unchecked Sendable`: test thread writes sequentially,
/// the ingress closure only reads).
final class ClockBox: @unchecked Sendable {
    var now: Date
    init(now: Date = Date(timeIntervalSince1970: 1_783_000_000)) {
        self.now = now
    }
}
