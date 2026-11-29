import Foundation
import SQLite3
import SlashVibeDomain
@testable import SlashVibeInfrastructure

/// OpenCode read-layer test assembly: a `session_v2` temp database + TUI holder record files, going through the real path
/// (real manifest source, real ViewerRegistry, real ingress / evidence source). The pid start time is supplied by an injected
/// fake, aligned with the record's `startedAt` to pass the registry's pid + start time check.
enum OpenCodeReadLayerHarness {

    static let baseMS = 1_783_000_000_000.0

    struct FixtureDirs: Sendable {
        let root: URL
        var databaseURL: URL { root.appendingPathComponent("opencode.db", isDirectory: false) }
        var viewersDir: URL { root.appendingPathComponent("opencode-viewers", isDirectory: true) }
    }

    static func makeDirs() throws -> FixtureDirs {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-opencode-readlayer-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let dirs = FixtureDirs(root: root)
        try FileManager.default.createDirectory(at: dirs.viewersDir, withIntermediateDirectories: true)
        return dirs
    }

    /// Builds the `session_v2` database (full column form; `dropColumns` trims columns to simulate an older schema version).
    @discardableResult
    static func makeDatabase(dirs: FixtureDirs, dropColumns: Set<String> = []) throws -> URL {
        let all: [(String, String)] = [
            ("id", "TEXT PRIMARY KEY"), ("parent_id", "TEXT"), ("title", "TEXT"),
            ("directory", "TEXT"), ("time_busy", "INTEGER"), ("time_idle", "INTEGER"),
            ("time_archived", "INTEGER"),
        ]
        let columns = all.filter { !dropColumns.contains($0.0) }
            .map { "\($0.0) \($0.1)" }
            .joined(separator: ", ")
        let db = try open(dirs.databaseURL)
        defer { sqlite3_close(db) }
        try exec(db, "CREATE TABLE session_v2 (\(columns));")
        return dirs.databaseURL
    }

    /// Inserts a top-level session row (time parameters are Unix milliseconds).
    static func insertSession(
        dirs: FixtureDirs,
        id: String,
        title: String? = nil,
        directory: String? = nil,
        busyMS: Double? = nil,
        idleMS: Double? = nil,
        archivedMS: Double? = nil
    ) throws {
        let db = try open(dirs.databaseURL)
        defer { sqlite3_close(db) }
        func value(_ v: Double?) -> String { v.map { "\($0)" } ?? "NULL" }
        try exec(db, """
        INSERT INTO session_v2 (id, title, directory, time_busy, time_idle, time_archived) \
        VALUES ('\(id)', \(title.map { "'\($0)'" } ?? "NULL"), \
        \(directory.map { "'\($0)'" } ?? "NULL"), \(value(busyMS)), \(value(idleMS)), \(value(archivedMS)));
        """)
    }

    /// Writes a TUI holder record (Codable keys = property names, same as the format the TUI plugin writes).
    static func writeViewerRecord(
        dirs: FixtureDirs,
        pid: Int32,
        sessionID: String?,
        updatedAtMS: Double,
        termProgram: String = "iTerm.app"
    ) throws {
        let object: [String: Any] = [
            "pid": pid,
            "startedAt": baseMS,
            "sessionID": sessionID ?? NSNull(),
            "tty": "/dev/ttys000",
            "termProgram": termProgram,
            "termSessionId": NSNull(),
            "tmuxPane": NSNull(),
            "updatedAt": updatedAtMS,
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: dirs.viewersDir.appendingPathComponent("\(pid).json", isDirectory: false))
    }

    /// Fake for the start time of the holder record's pid: always returns `.alive(base)`, aligned with `startedAt`
    /// of `writeViewerRecord`.
    static func launchTimeFake() -> @Sendable (Int32) -> ProcessLaunchTimeQuery {
        let started = Date(timeIntervalSince1970: baseMS / 1_000)
        return { _ in .alive(started) }
    }

    private static func open(_ url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        guard sqlite3_open_v2(
            url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil
        ) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw NSError(domain: "OpenCodeReadLayerHarness", code: 1)
        }
        // Fixture writes and the reads of the object-under-test owner's live connection access the same database file concurrently; lock conflicts must wait
        // for the read to release, and must not immediately throw "database is locked".
        sqlite3_busy_timeout(db, 2_000)
        return db
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &errorPointer) == SQLITE_OK else {
            let message = errorPointer.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errorPointer)
            throw NSError(domain: "OpenCodeReadLayerHarness", code: 2, userInfo: [
                NSLocalizedDescriptionKey: message
            ])
        }
    }
}
