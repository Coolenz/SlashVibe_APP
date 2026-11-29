import Foundation
import SQLite3

/// Generic SQLite migration framework (PRAGMA user_version, single source of truth).
///
/// Each schema change = one ordered `Migration`, executed in ascending `version` order when the DB is opened:
/// read `PRAGMA user_version` (current), run all migrations with `version > current`, each
/// wrapped in one transaction, then set `PRAGMA user_version = version`. Version gating guarantees each
/// migration runs only once on a given database, which makes it naturally idempotent and able to handle any upgrade path (1→2, 1→5…).
///
    /// Design trade-off: the Migration #1 baseline (`AppDatabaseSchemaRegistry.allStatements`, all
    /// `IF NOT EXISTS`) carries the full schema from the flattening and creates everything in one go. Before launch, schema changes
    /// edit the baseline directly without appending migrations, and existing dev databases are reset with Scripts/dev/reset_first_launch.sh;
    /// after launch, incremental changes only append migrations and never rewrite the baseline — the single source of truth is the migrations,
    /// avoiding drift between two sources of truth.
    /// All-IF-NOT-EXISTS stays compatible with dev databases created by old code at `user_version = 0` (a no-op for existing tables).
///
/// This is Infrastructure-internal machinery and does not involve Domain; `runMigrations` runs on the raw connection
/// (same context as `AppSQLiteDatabase.openEnsuringSchema`) and does not go through the actor API.
enum AppDatabaseMigrator {

    struct Migration: Sendable {
        /// The `PRAGMA user_version` set after this migration finishes. Must be globally unique and strictly increasing.
        let version: Int
        /// Human-readable, unique migration name (for diagnostics; not persisted).
        let name: String
        /// SQL statements executed in order; the whole migration is wrapped in one transaction.
        let statements: [String]
    }

    /// Global ordered migration table. New migrations **are only appended to the end**, with version `last + 1`; history entries are never changed.
    static let migrations: [Migration] = [
        Migration(
            version: 1,
            name: "initial schema",
            // Full baseline DDL (stats / dictionary / records; the three DEBUG tables sceneCaptureDebug /
            // recordEvaluation / recordExportMarker and task_stats
            // have been removed; orphan tables in old databases are not cleaned up).
            statements: AppDatabaseSchemaRegistry.allStatements
        ),
        Migration(
            // The version must be greater than any user_version a database in the wild may hold: v0.3.5–0.3.9 shipped with migration history #1–#6
            // (existing databases have user_version ≤ 6); v0.3.10 flattened into the v1 baseline but does not write back old databases' version numbers.
            version: 7,
            name: "dictation records interrupted flag",
            // Recognition-interrupted marker: records that stopped settling after a closed marker during recording (the first half of the text may be non-empty,
            // and state cannot be derived from rawText). The retry transition resets it to 0 via UPDATE (the outcome is overridden by the retry).
            statements: [
                "ALTER TABLE dictation_records ADD COLUMN interrupted INTEGER NOT NULL DEFAULT 0;",
            ]
        ),
        Migration(
            version: 8,
            name: "dictionary entry source and rejected learned words",
            // Auto-add to dictionary: the origin of a word (manual / learned), and auto words the user has deleted (never auto-added back).
            // Existing words are all recorded as manual.
            statements: [
                "ALTER TABLE dictionary_entries ADD COLUMN source TEXT NOT NULL DEFAULT 'manual';",
                """
                CREATE TABLE IF NOT EXISTS dictionary_rejected_learned (
                    word_key TEXT PRIMARY KEY,
                    rejected_at REAL NOT NULL
                );
                """,
            ]
        ),
        Migration(
            version: 9,
            name: "daily usage counters",
            // Local counters for product decisions: accumulated by local date × counter name × dimension, storing only counts and durations, never content.
            // The dimension is an App bundle id, an Agent product name, or a result category; empty string when there is no dimension.
            statements: [
                """
                CREATE TABLE IF NOT EXISTS usage_counters (
                    day TEXT NOT NULL,
                    name TEXT NOT NULL,
                    dimension TEXT NOT NULL DEFAULT '',
                    value REAL NOT NULL DEFAULT 0 CHECK (value >= 0),
                    PRIMARY KEY (day, name, dimension)
                );
                """,
            ]
        ),
    ]

    /// The schema version the current database has reached (`PRAGMA user_version`). 0 for a brand-new database.
    static func currentUserVersion(on connection: OpaquePointer?) throws -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK else {
            throw AppSQLiteDatabaseError.prepareFailed(lastErrorMessage(connection))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Runs all pending migrations (`version > current`), one transaction each.
    /// If any statement fails → ROLLBACK and throw (migrations already succeeded are COMMITted with version set and never rerun).
    static func runMigrations(on connection: OpaquePointer?) throws {
        let current = try currentUserVersion(on: connection)
        for migration in migrations where migration.version > current {
            try execute(on: connection, "BEGIN IMMEDIATE TRANSACTION;")
            do {
                for sql in migration.statements {
                    try execute(on: connection, sql)
                }
                try execute(on: connection, "PRAGMA user_version = \(migration.version);")
                try execute(on: connection, "COMMIT;")
            } catch {
                _ = try? execute(on: connection, "ROLLBACK;")
                throw error
            }
        }
    }

    /// The version the database should be at after all migrations have run; for tests and diagnostics.
    static var latestVersion: Int { migrations.last?.version ?? 0 }

    // MARK: - Internals

    private static nonisolated func execute(on connection: OpaquePointer?, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(connection, sql, nil, nil, &errorMessage) != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? lastErrorMessage(connection)
            sqlite3_free(errorMessage)
            throw AppSQLiteDatabaseError.schemaFailed(message)
        }
    }

    private static nonisolated func lastErrorMessage(_ db: OpaquePointer?) -> String {
        guard let db else { return "SQLite connection unavailable" }
        if let cString = sqlite3_errmsg(db) {
            return String(cString: cString)
        }
        return "Unknown SQLite error"
    }
}
