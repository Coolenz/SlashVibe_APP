import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SQLite3

/// OpenCode session manifest source: reads the authoritative session database `session_v2` of the background service.
///
/// Shaped after the actor fan-out exemplar of `CodexThreadsIndexOwner`: each subscriber first receives the full snapshot and afterwards only changed rows;
/// schema drift reports an explicit error and terminates the manifest stream. The only driver is TTL reconciliation (the engine's 3 s tick calls `reconcile()`) —
/// the manifest serves only discovery and titles, and a 3 s latency does not affect live frames.
///
/// - Column contract: `session_v2` is OpenCode's internal storage, and the schema adds and removes columns across versions (2.0.x has no
///   `time_busy`). The required columns are only `id`
///   (identifies the session) and `parent_id` (distinguishes child sessions); a missing table or missing required column = drift, stop reading; the other columns
///   are optional, columns are assembled per `PRAGMA table_info`, and a missing column only nulls that column's field.
/// - Only top-level sessions are delivered: child sessions (`parent_id` non-empty) belong to the parent session and do not create a separate card.
/// - Activity time (design/agents/opencode.md "Discovery") takes `max(time_busy, time_idle)`: advanced only at turn start and end;
///   when both columns are missing the activity value is empty, and the discovery side skips it by `.skip` (the missing semantics of `OpenCodeSessionIngress.refresh()`
///   ). `time_updated` is advanced by renames and archiving and is not used as activity time.
/// - Archived = `time_archived` non-empty; deleted = the whole row vanishes (no tombstone, ingress wraps up by tracked state).
/// - Opened with READWRITE and issuing only SELECT: a WAL database opened read-only fails when `-shm` is missing.
public actor OpenCodeSessionIndexOwner: SessionManifestSourceOwner {
    struct Row: Equatable {
        let entry: SessionManifestEntry
        let directory: String?
    }

    enum ReadOutcome {
        case rows([Row], missingOptionals: Set<String>)
        case transientFailure
        case drift(String)
    }

    static let requiredColumns: Set<String> = ["id", "parent_id"]
    static let optionalColumns: Set<String> = [
        "title", "directory", "time_busy", "time_idle", "time_archived",
    ]
    static let deliveredRowsLimit = 200

    private let databaseURL: URL
    private let fileManager: FileManager
    private var snapshot: [String: Row] = [:]
    private var subscribers: [UUID: AsyncStream<SessionManifestEntry>.Continuation] = [:]
    private var isStarted = false
    private var isStopped = false
    private var isReconciling = false
    private var hasReportedDrift = false
    /// The warning for missing optional columns is sent only once: reconciliation ticks every 3 s, and resending every tick would spam the log.
    private var hasReportedMissingOptionals = false

    public init(
        databaseURL: URL = AgentMonitorPaths.openCodeDatabaseURL(),
        fileManager: FileManager = .default
    ) {
        self.databaseURL = databaseURL
        self.fileManager = fileManager
    }

    public func makeEntriesStream() -> AsyncStream<SessionManifestEntry> {
        let (stream, continuation) = AsyncStream.makeStream(of: SessionManifestEntry.self)
        guard !isStopped, !hasReportedDrift else {
            continuation.finish()
            return stream
        }
        for row in snapshot.values { continuation.yield(row.entry) }
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }

    /// Working directory of the session (used by the descriptor delivered on discovery).
    public func directory(forSessionID sessionID: String) -> String? {
        snapshot[sessionID]?.directory
    }

    public func activate() async {
        if isStopped { preconditionFailure("activate() after shutdown(): manifest source has terminated and cannot be revived") }
        isStarted = true
        await reconcile()
    }

    public func deactivate() async {
        isStarted = false
    }

    public func shutdown() async {
        isStarted = false
        isStopped = true
        finishSubscribers()
    }

    public func reconcile() async {
        guard isStarted, !isStopped, !hasReportedDrift, !isReconciling else { return }
        // OpenCode not installed / service never ran: no database file, equivalent to an empty manifest.
        guard fileManager.fileExists(atPath: databaseURL.path) else { return }
        isReconciling = true
        defer { isReconciling = false }
        switch await Self.readOutcome(databaseURL: databaseURL) {
        case .rows(let rows, let missingOptionals):
            apply(rows)
            if !missingOptionals.isEmpty, !hasReportedMissingOptionals {
                hasReportedMissingOptionals = true
                SlashVibeLog.log(
                    "openCodeSessionIndex optional columns missing: \(missingOptionals.sorted().joined(separator: ","))",
                    category: .agent,
                    level: .warning
                )
            }
        case .transientFailure:
            break
        case .drift(let detail):
            SlashVibeLog.log("openCodeSessionIndex drift: \(detail)", category: .agent, level: .error)
            hasReportedDrift = true
            finishSubscribers()
        }
    }

    private func apply(_ rows: [Row]) {
        var seen = Set<String>()
        for row in rows {
            let id = row.entry.sessionID.productSessionID
            seen.insert(id)
            if snapshot[id] != row { deliver(row.entry) }
            snapshot[id] = row
        }
        for id in snapshot.keys where !seen.contains(id) { snapshot[id] = nil }
    }

    private func deliver(_ entry: SessionManifestEntry) {
        for (id, continuation) in subscribers {
            if case .terminated = continuation.yield(entry) { subscribers[id] = nil }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers[id] = nil
    }

    private func finishSubscribers() {
        let doomed = Array(subscribers.values)
        subscribers.removeAll()
        for continuation in doomed { continuation.finish() }
    }

    // MARK: - Read the database (outside the actor)

    nonisolated static func readOutcome(databaseURL: URL) async -> ReadOutcome {
        var connection: OpaquePointer?
        let openResult = sqlite3_open_v2(databaseURL.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard openResult == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            return .transientFailure
        }
        defer { sqlite3_close(connection) }
        sqlite3_busy_timeout(connection, 100)

        guard let columns = tableColumns(connection) else { return .transientFailure }
        if columns.isEmpty { return .drift("session_v2 table missing") }
        let missing = requiredColumns.subtracting(columns)
        if !missing.isEmpty { return .drift("session_v2 missing columns: \(missing.sorted().joined(separator: ","))") }
        let missingOptionals = optionalColumns.subtracting(columns)

        // Missing optional columns are filled with NULL placeholders, the SELECT column order is fixed, and row parsing takes values by position.
        func column(_ name: String) -> String { columns.contains(name) ? name : "NULL" }
        let activityOrder: String
        switch (columns.contains("time_busy"), columns.contains("time_idle")) {
        case (true, true): activityOrder = "MAX(COALESCE(time_busy, 0), COALESCE(time_idle, 0))"
        case (true, false): activityOrder = "COALESCE(time_busy, 0)"
        case (false, true): activityOrder = "COALESCE(time_idle, 0)"
        // When both time columns are missing the ordering has no business meaning; a constant 0 cannot be used — SQLite resolves a pure-number ORDER BY
        // item as a result column ordinal, whose valid range starts at 1.
        case (false, false): activityOrder = "1"
        }
        let query = """
        SELECT id, \(column("title")), \(column("directory")), \(column("time_busy")), \(column("time_idle")), \(column("time_archived")) FROM session_v2 \
        WHERE parent_id IS NULL \
        ORDER BY \(activityOrder) DESC \
        LIMIT \(deliveredRowsLimit);
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK else { return .transientFailure }
        defer { sqlite3_finalize(statement) }

        var rows: [Row] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let idText = sqlite3_column_text(statement, 0) {
                let busy = sqlite3_column_int64(statement, 3)
                let idle = sqlite3_column_int64(statement, 4)
                let activityMS = max(busy, idle)
                let title = sqlite3_column_text(statement, 1).map { String(cString: $0) }
                    .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                let directory = sqlite3_column_text(statement, 2).map { String(cString: $0) }
                rows.append(Row(
                    entry: SessionManifestEntry(
                        sessionID: SessionID(product: .openCode, productSessionID: String(cString: idText)),
                        title: title,
                        lastActivityAt: activityMS > 0 ? Date(timeIntervalSince1970: TimeInterval(activityMS) / 1_000) : nil,
                        recordPath: databaseURL,
                        isArchived: sqlite3_column_type(statement, 5) != SQLITE_NULL
                    ),
                    directory: directory.flatMap { $0.isEmpty ? nil : $0 }
                ))
            }
            step = sqlite3_step(statement)
        }
        // On interruption only partial rows were read: discard the whole round to avoid the diff wrongly clearing the snapshot.
        return step == SQLITE_DONE ? .rows(rows, missingOptionals: missingOptionals) : .transientFailure
    }

    /// Column names of `session_v2`; returns an empty set if the table does not exist, and nil if PRAGMA fails.
    private nonisolated static func tableColumns(_ connection: OpaquePointer) -> Set<String>? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "PRAGMA table_info(session_v2);", -1, &statement, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(statement) }
        var columns = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) { columns.insert(String(cString: name)) }
        }
        return columns
    }
}
