import Foundation
import SlashVibeDeviceProtocols
import Testing
import SQLite3
@testable import SlashVibeInfrastructure

@Suite("AppDatabaseMigrator")
struct AppDatabaseMigratorTests {

    @Test
    func freshDbBuildsFullBaselineSchema() async throws {
        let url = try tempDBURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let connection = try openConnection(at: url)
        defer { sqlite3_close_v2(connection) }

        try AppDatabaseMigrator.runMigrations(on: connection)

        #expect(try AppDatabaseMigrator.currentUserVersion(on: connection) == AppDatabaseMigrator.latestVersion)
        // The version must be greater than what a library in the field may hold (releases before v0.3.9 carry migration history up to #6)
        #expect(AppDatabaseMigrator.latestVersion > 6)
        // token convention: the baseline is already the monthly aggregate table; the old per-session-row table does not exist.
        #expect(try tableExists("token_monthly_usage", on: connection))
        #expect(try !tableExists("token_session_stats", on: connection))
        // dictation_records baseline already contains all columns.
        let columns = try columnNames(for: "dictation_records", on: connection)
        #expect(columns.contains("server_session_id"))
        #expect(columns.contains("variant"))
        #expect(columns.contains("second_pass"))
        #expect(columns.contains("audio_bytes"))
        #expect(columns.contains("no_speech"))
    }

    @Test
    func rerunIsIdempotent() async throws {
        let url = try tempDBURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let connection = try openConnection(at: url)
        defer { sqlite3_close_v2(connection) }

        try AppDatabaseMigrator.runMigrations(on: connection)
        try AppDatabaseMigrator.runMigrations(on: connection)

        #expect(try AppDatabaseMigrator.currentUserVersion(on: connection) == AppDatabaseMigrator.latestVersion)
    }

    // MARK: - Helpers

    /// `sqlite_master` table existence check.
    private func tableExists(_ table: String, on connection: OpaquePointer?) throws -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = ?;", -1, &statement, nil) == SQLITE_OK else {
            throw AppSQLiteDatabaseError.prepareFailed("table exists prepare failed")
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, table, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        return sqlite3_column_int64(statement, 0) > 0
    }

    private func tempDBURL() throws -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("migrator-\(UUID().uuidString).sqlite", isDirectory: false)
    }

    private func openConnection(at url: URL) throws -> OpaquePointer {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(db))
            sqlite3_close_v2(db)
            throw AppSQLiteDatabaseError.openFailed(message)
        }
        guard let connection = db else {
            throw AppSQLiteDatabaseError.openFailed("SQLite connection is nil")
        }
        return connection
    }

    private func exec(_ connection: OpaquePointer?, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(connection, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "SQLite exec failed"
            sqlite3_free(errorMessage)
            throw AppSQLiteDatabaseError.schemaFailed(message)
        }
    }

    /// Each row of `PRAGMA table_info(<table>)`: cid, name, type, notnull, dflt_value, pk.
    private func columnNames(for table: String, on connection: OpaquePointer?) throws -> [String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "PRAGMA table_info(\(table));", -1, &statement, nil) == SQLITE_OK else {
            throw AppSQLiteDatabaseError.prepareFailed("table_info prepare failed")
        }
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let cString = sqlite3_column_text(statement, 1) {
                names.append(String(cString: cString))
            }
        }
        return names
    }
}
