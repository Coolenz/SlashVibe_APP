import Foundation
import SlashVibeDeviceProtocols
import SQLite3

public enum AppDatabasePaths {
    public static func defaultStoreURL(fileManager: FileManager = .default) -> URL {
        AppSupportPaths.root(fileManager: fileManager)
            .appendingPathComponent("slashvibe.sqlite", isDirectory: false)
    }
}

enum AppSQLiteDatabaseError: Error, Equatable {
    case openFailed(String)
    case schemaFailed(String)
    case prepareFailed(String)
    case bindFailed
    case stepFailed(String)
    case invalidValue
}

enum SQLiteBindingValue {
    case int(Int64)
    case double(Double)
    case text(String)
}

struct AppSQLiteStatement {
    let sql: String
    let bindings: [SQLiteBindingValue]

    init(_ sql: String, bindings: [SQLiteBindingValue] = []) {
        self.sql = sql
        self.bindings = bindings
    }
}

enum SQLiteColumnValue: Equatable {
    case integer(Int64)
    case real(Double)
    case text(String)
    case null
}

struct SQLiteRow {
    let values: [SQLiteColumnValue]

    func int64Value(at index: Int) -> Int64? {
        guard values.indices.contains(index), case .integer(let value) = values[index] else { return nil }
        return value
    }

    func intValue(at index: Int) -> Int? {
        int64Value(at: index).map(Int.init)
    }

    func doubleValue(at index: Int) -> Double? {
        guard values.indices.contains(index), case .real(let value) = values[index] else { return nil }
        return value
    }

    func textValue(at index: Int) -> String? {
        guard values.indices.contains(index), case .text(let value) = values[index] else { return nil }
        return value
    }
}

/// The only SQLite connection owner in the App.
/// All feature stores access the same database file through this actor; a feature owns only its own tables.
public actor AppSQLiteDatabase {
    private let databaseURL: URL
    private nonisolated(unsafe) var connection: OpaquePointer?

    public init(databaseURL: URL = AppDatabasePaths.defaultStoreURL()) throws {
        self.databaseURL = databaseURL
        self.connection = try Self.openEnsuringSchema(databaseURL: databaseURL)
    }

    deinit {
        if let connection {
            sqlite3_close_v2(connection)
        }
    }

    @discardableResult
    func execute(_ sql: String, bindings: [SQLiteBindingValue] = []) throws -> Int {
        guard let connection else {
            throw AppSQLiteDatabaseError.stepFailed("SQLite connection unavailable")
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else {
            throw AppSQLiteDatabaseError.prepareFailed(Self.lastErrorMessage(connection))
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw AppSQLiteDatabaseError.stepFailed(Self.lastErrorMessage(connection))
        }
        return Int(sqlite3_changes(connection))
    }

    func query(_ sql: String, bindings: [SQLiteBindingValue] = []) throws -> [SQLiteRow] {
        guard let connection else {
            throw AppSQLiteDatabaseError.stepFailed("SQLite connection unavailable")
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else {
            throw AppSQLiteDatabaseError.prepareFailed(Self.lastErrorMessage(connection))
        }
        defer { sqlite3_finalize(statement) }

        try bind(bindings, to: statement)

        var rows: [SQLiteRow] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else {
                throw AppSQLiteDatabaseError.stepFailed(Self.lastErrorMessage(connection))
            }

            let columnCount = Int(sqlite3_column_count(statement))
            var values: [SQLiteColumnValue] = []
            values.reserveCapacity(columnCount)
            for index in 0..<columnCount {
                values.append(Self.columnValue(statement: statement, index: Int32(index)))
            }
            rows.append(SQLiteRow(values: values))
        }
        return rows
    }

    /// Executes statements in order within one SQLite transaction, returning the number of rows each statement affected.
    /// Any statement failure ROLLBACKs and throws.
    @discardableResult
    func runTransaction(_ statements: [AppSQLiteStatement]) throws -> [Int] {
        try execute("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let changes = try statements.map { statement in
                try execute(statement.sql, bindings: statement.bindings)
            }
            try execute("COMMIT;")
            return changes
        } catch {
            _ = try? execute("ROLLBACK;")
            throw error
        }
    }

    private func bind(_ values: [SQLiteBindingValue], to statement: OpaquePointer?) throws {
        guard let statement else { throw AppSQLiteDatabaseError.bindFailed }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let result: Int32
            switch value {
            case .int(let intValue):
                result = sqlite3_bind_int64(statement, position, intValue)
            case .double(let doubleValue):
                result = sqlite3_bind_double(statement, position, doubleValue)
            case .text(let stringValue):
                result = sqlite3_bind_text(statement, position, stringValue, -1, appSQLiteTransient)
            }
            guard result == SQLITE_OK else {
                throw AppSQLiteDatabaseError.bindFailed
            }
        }
    }

    private static nonisolated func openEnsuringSchema(databaseURL: URL) throws -> OpaquePointer {
        let parent = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(databaseURL.path, &db, flags, nil) != SQLITE_OK {
            let message = lastErrorMessage(db)
            sqlite3_close_v2(db)
            throw AppSQLiteDatabaseError.openFailed(message)
        }
        guard let connection = db else {
            throw AppSQLiteDatabaseError.openFailed("SQLite connection is nil")
        }

        try execute(on: connection, "PRAGMA foreign_keys = ON;")
        try execute(on: connection, "PRAGMA journal_mode = WAL;")
        try execute(on: connection, "PRAGMA busy_timeout = 5000;")

        try AppDatabaseMigrator.runMigrations(on: connection)
        return connection
    }

    private static nonisolated func execute(on connection: OpaquePointer?, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(connection, sql, nil, nil, &errorMessage) != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? lastErrorMessage(connection)
            sqlite3_free(errorMessage)
            throw AppSQLiteDatabaseError.schemaFailed(message)
        }
    }

    private static nonisolated func columnValue(
        statement: OpaquePointer?,
        index: Int32
    ) -> SQLiteColumnValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            if let cString = sqlite3_column_text(statement, index) {
                return .text(String(cString: cString))
            }
            return .null
        case SQLITE_NULL:
            return .null
        default:
            return .null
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

/// DDL registered per feature. These statements are applied as migration #1 (initial schema) by
/// `AppDatabaseMigrator`; incremental changes are managed by appending migrations and are not redefined here.
/// (The three DEBUG tables sceneCaptureDebug / recordEvaluation / recordExportMarker and
/// task_stats have been retired as a whole; orphan tables in old databases are not DROPped and take no part in any read or write.)
enum AppDatabaseSchemaRegistry {
    static var allStatements: [String] {
        statsStatements
            + dictionaryStatements
            + recordsStatements
    }
}

private let appSQLiteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
