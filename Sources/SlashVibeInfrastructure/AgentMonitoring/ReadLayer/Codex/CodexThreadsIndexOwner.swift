import Foundation
import SlashVibeDeviceProtocols
import SQLite3
import SlashVibeDomain

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Driving source through which an entry first entered the manifest stream (for discovery diagnostic logs, not part of the business contract; aligned with the Claude
/// registry source's `RegistryDiscoveryAttribution`).
enum ThreadsDiscoveryAttribution: String, Sendable {
    /// Cold-start batch reconciliation of `start()`.
    case coldStart
    /// Reconciliation triggered by an FSEvents event.
    case event
    /// Periodic reconciliation of the tick engine (TTL).
    case ttl
}

/// Codex threads persisted index source (design/read-layer.md section "Unified read layer"):
/// the sole read owner of the `threads` table of `~/.codex/state_*.sqlite`, conforming to the manifest snapshot stream
/// (`SessionManifestSource`).
///
/// **Why there is no session index source (session_index.jsonl)**: the anchor of the original design, "index append = GUI
/// discovery signal + name-change signal", has been removed by Codex — in 26.928.20755 it was verified
/// that after `thread/start` + a full turn the threads table gets a row while the index gets zero appends; the codex binary keeps only
/// read-side symbols (scan_index_from_end_by_id / Deserialize), and the desktop JS and
/// app.asar.unpacked have zero references. The index is a frozen legacy; discovery and name signals are all carried by this source reading the
/// threads table directly (covering GUI / CLI / subagents entirely; the threads table has been verified to cover the full set of rollouts).
///
/// **Driving**: FSEvents (the `~/.codex` root, filtering hits on `state_*.sqlite{,-wal,-shm}` and
/// the watch root itself) + TTL snapshot reconciliation (the engine wakes `reconcile()` every 3s, covering FSEvents dropped events
/// and Codex upgrades swapping the database file — every reconciliation re-resolves the highest version number). In WAL mode writes land first in
/// the `-wal` sidecar, and an event means "the threads table changed".
///
/// **Manifest semantics**: isomorphic to the Claude GUI store source — cold-start batch; an event triggers a full SELECT + in-memory
/// diff (the table has hundreds of rows, negligible cost) and delivers only changed entries; TTL reconciliation idempotently redelivers all entries
/// (the carrier for re-evaluating the gate when the GUI opens later). The entry `lastActivityAt` = `recency_at_ms` (the real
/// turn start time, see the comment in readRows; `updated_at` contains load-touch noise and is not read).
/// A row's `rollout_path` is delivered as `recordPath` only while that file is on disk: Codex compresses an idle rollout to
/// `<rollout>.jsonl.zst` and leaves the `.jsonl` path in the table, and a path without a file is nothing to tail or to count.
/// The archive bit (`archived=1` → `isArchived`) is the sole removal signal, with no tombstones. Child-thread rows
/// (`hiddenThreadSources`: task subagent / Guardian review thread) are not delivered — the turn observation of child-thread
/// rollouts belongs to the parent session under current semantics and does not create a separate card.
///
/// **Read failures fall into two kinds**: schema drift (the threads table or a dependent column missing) = an error log + the manifest stream
/// terminating — Codex only lacks columns when it deliberately changes the schema, and an empty title read cannot be told apart from "no title", so drift must be
/// explicitly visible rather than silently degraded; open failure and SQL interruption (the column-catalog→open race of a database swap on upgrade,
/// sidecar switching, IO errors) = transient, with an error log + skipping that round, the manifest stream does not terminate, and the next tick's
/// reconciliation self-heals.
///
/// **Open mode READWRITE** (verified):
/// a WAL database opened read-only fails directly with SQLITE_CANTOPEN after Codex deletes the sidecar at exit checkpoint;
/// this source only issues SELECT, and concurrency safety is guaranteed by SQLite file locks.
///
/// **Concurrency model (actor fan-out exemplar — the manifest owner of a new provider should be implemented in this shape)**:
/// isolation carries all synchronization. Heavy IO (the full SQLite SELECT) runs in nonisolated async static
/// methods — an async nonisolated function runs on the global concurrent executor and does not occupy the actor
/// thread; microsecond-level small IO (directory enumeration) stays in the isolated section. Diff + fan-out complete atomically in one
/// isolated section with no await (snapshot, subscriber table and delivery at the same instant).
/// `onTermination` only creates a Task (the actor has no "block while holding a lock in a callback" shape, so finish cannot
/// self-deadlock); termination goes through an explicit `shutdown()` (an actor's deinit cannot reach isolated state).
/// Concurrent reconciliation (a TTL tick and an FSEvents event arriving together) is merged via `isReconciling` — at most one database read is
/// running at a time, and a merged-away trigger is backstopped by the 3s TTL tick.
public actor CodexThreadsIndexOwner: SessionManifestSourceOwner {

    /// Manifest subscribers: one independent stream per consumer, with `onTermination` removing asynchronously (idempotent).
    private var entrySubscribers: [UUID: AsyncStream<SessionManifestEntry>.Continuation] = [:]

    /// Infra-side facts of a threads row: the descriptor for creating a card (cwd), the claim's occurredAt
    /// (created_at) and the source marker. Not entering the Domain entry — the shallowest common layer (cwd / creation time
    /// are consumed only by Codex card creation).
    public struct ThreadFacts: Sendable, Equatable {
        public let cwd: String?
        public let createdAt: Date?
        public let originator: String?
        public let threadSource: String?
    }

    /// Internal row snapshot (diff baseline).
    private struct Row: Equatable {
        var entry: SessionManifestEntry
        var facts: ThreadFacts
    }

    /// Result of one database read round: success (with a manifest truncation marker) / transient failure (error log written, that round
    /// skipped) / schema drift (terminal, detail goes into the drift log).
    private enum ReadOutcome {
        case rows([Row], truncated: Bool)
        case transientFailure
        case drift(String)
    }

    /// Schema validation result.
    private enum SchemaCheck {
        case ok
        case transientFailure
        case drift(String)
    }

    /// Dependent columns (any one missing = schema drift). `name` is nullable (compatibility for old databases without that column falling back to `title`
    /// is not kept — Codex desktop now carries `name` everywhere, and explicitly reporting drift is better than silent compatibility).
    private static let requiredColumns: Set<String> = [
        "id", "rollout_path", "title", "name", "cwd", "archived",
        "recency_at", "recency_at_ms", "created_at", "source", "originator", "thread_source",
    ]

    /// Child-thread kinds that are not delivered (turn observation belongs to the parent session, no separate card): `subagent` = task
    /// subagent; `guardian_review` = the Guardian security review thread launched by Codex Desktop in the auto_review tier.
    /// User-initiated kinds (such as `voice_chat`) are not in the list.
    private static let hiddenThreadSources: Set<String> = ["subagent", "guardian_review"]

    /// Manifest cap: top-N of `ORDER BY recency_at_ms DESC` (index order), taking
    /// `AgentMonitorConstants.manifestLimit` — manifest = display range = follow
    /// range, with the constant having a single source in the Domain.
    static let deliveredRowsLimit = AgentMonitorConstants.manifestLimit

    private let codexHomeURL: URL
    private let fileManager: FileManager
    private let watcher: DirectoryEventWatcher
    private var snapshotByThreadID: [String: Row] = [:]
    private var consumerTask: Task<Void, Never>?
    private var isStarted = false
    private var isStopped = false
    private var hasReportedDrift = false
    /// Reconciliation merge edge: set while a database read is in progress, reset after the read + apply completes.
    private var isReconciling = false
    /// State edge of the manifest truncation log (log once on entering the truncated state, reset on leaving).
    private var hasLoggedManifestTruncation = false

    public init(
        codexHomeURL: URL? = nil,
        fileManager: FileManager = .default,
        watcherLatency: TimeInterval = 0.5
    ) {
        let homeURL = codexHomeURL ?? Self.defaultCodexHomeURL(fileManager: fileManager)
        self.codexHomeURL = homeURL
        self.fileManager = fileManager
        self.watcher = DirectoryEventWatcher(
            rootURL: homeURL,
            latency: watcherLatency
        )
    }

    /// Subscribe to the manifest stream: each call returns an independent new stream and replays the full in-memory snapshot (activity time descending,
    /// same contract as delivery order) — resubscription does not depend on the next TTL tick; a subscription before cold-start reconciliation replays
    /// empty and waits for the first delivery. After the terminal state, subscription terminates immediately.
    public func makeEntriesStream() -> AsyncStream<SessionManifestEntry> {
        // After the terminal state (shutdown / schema drift) a subscription terminates immediately — drift has terminal semantics
        // for the manifest stream, and a late subscriber must not get a live stream that never ends.
        if isStopped || hasReportedDrift {
            let (stream, continuation) = AsyncStream.makeStream(
                of: SessionManifestEntry.self,
                bufferingPolicy: .bufferingNewest(1024)
            )
            continuation.finish()
            return stream
        }
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: SessionManifestEntry.self,
            bufferingPolicy: .bufferingNewest(1024)
        )
        for row in snapshotByThreadID.values.sorted(by: Self.isNewer) {
            continuation.yield(row.entry)
        }
        entrySubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            // Only create a Task: removal is serialized through the actor mailbox, and is idempotent if late.
            Task { [weak self] in await self?.removeEntrySubscriber(id) }
        }
        return stream
    }

    private func removeEntrySubscriber(_ id: UUID) {
        entrySubscribers[id] = nil
    }

    /// `~/.codex` (the common parent directory of the state database and the session index).
    public static func defaultCodexHomeURL(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
    }

    /// Start: cold-start batch delivery → start FSEvents consumption. Idempotent; cannot be started again after the terminal state.
    /// Cold-start reconciliation runs in the consumer task — the full disk read does not land on the caller thread. Each activation round resubscribes
    /// to the event stream: cancelling the previous consumer task only terminates its own subscription. Create the consumer task first, then
    /// `watcher.activate()` (assembly-order constraint, design/mechanisms.md "Startup, pause and exit": start the stream's consumer first, then activate the producer).
    public func activate() {
        if isStopped {
            preconditionFailure("activate() after shutdown(): manifest source has terminated and cannot be revived")
        }
        guard !isStarted else { return }
        isStarted = true

        let watcher = self.watcher
        consumerTask = Task { [weak self] in
            await self?.reconcileColdStart()
            for await changedPaths in watcher.makeEventsStream() {
                await self?.handleChangedPaths(changedPaths)
            }
        }
        watcher.activate()
    }

    /// Cold-start reconciliation (runs in the consumer task — the full disk read does not land on the caller thread).
    private func reconcileColdStart() async {
        guard isStarted, !isStopped else { return }
        await runReconcile(deliverUnchanged: false, driver: .coldStart)
    }

    /// TTL reconciliation (engine 3s wake): full re-read + idempotent redelivery of all entries (both changed and unchanged are
    /// delivered — consumers use it to re-evaluate the discovery gate, the carrier for late discovery in the GUI-opens-later scenario).
    /// FSEvents dropped events and Codex upgrades swapping the database file are both backstopped by this tick.
    public func reconcile() async {
        guard isStarted, !isStopped else { return }
        await runReconcile(deliverUnchanged: true, driver: .ttl)
    }

    /// Gate deactivated: stop FSEvents and event consumption, keep the stream and snapshot for reuse on reactivation.
    /// Take the consumer task and reset the start state first, then await — with the order reversed, the consumer task re-entering the actor
    /// during the await suspension would see a stale start state.
    public func deactivate() async {
        let task = takeConsumerTask()
        watcher.deactivate()
        task?.cancel()
        await task?.value
    }

    /// Process exit path: permanently end the manifest stream.
    public func shutdown() async {
        await deactivate()
        guard !isStopped else { return }
        isStopped = true
        watcher.shutdown()
        finishEntrySubscribers()
    }

    /// Look up session facts in the delivered snapshot (for ingress card creation / paging; reads the cache with zero IO).
    public func threadFacts(forThreadID threadID: String) -> ThreadFacts? {
        snapshotByThreadID[threadID]?.facts
    }

    // MARK: - Reconciliation

    /// FSEvents batch handling: a read is triggered only on a hit of the state database file (or the watch root itself = the system requires full reconciliation);
    /// other high-frequency churn under `~/.codex` (rollout line writes, temp files) only pays the path filtering
    /// cost and does not touch SQL.
    private func handleChangedPaths(_ paths: [URL]) async {
        guard isStarted, !isStopped else { return }
        let databaseTouched = paths.contains { url in
            url == codexHomeURL || Self.isStateDatabasePath(url.lastPathComponent)
        }
        guard databaseTouched else { return }
        await runReconcile(deliverUnchanged: false, driver: .event)
    }

    /// One reconciliation round: read the database (outside the actor, on the global concurrent executor) → apply (isolated section with no await,
    /// diff + fan-out completing atomically with the snapshot). A concurrent trigger arriving during a database read is merged directly —
    /// changes written after the read began are not in this round's result, and a merged-away trigger is backstopped by the 3s TTL tick.
    private func runReconcile(deliverUnchanged: Bool, driver: ThreadsDiscoveryAttribution) async {
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }

        guard let databaseURL = resolveLatestDatabaseURL() else { return }
        let outcome = await Self.readOutcome(databaseURL: databaseURL)
        switch outcome {
        case let .rows(rows, truncated):
            apply(rows: rows, truncated: truncated, deliverUnchanged: deliverUnchanged, driver: driver)
        case .transientFailure:
            break
        case let .drift(detail):
            reportDrift(detail)
        }
    }

    /// Diff + delivery + manifest truncation log (isolated section, no await in the call chain).
    private func apply(
        rows: [Row],
        truncated: Bool,
        deliverUnchanged: Bool,
        driver: ThreadsDiscoveryAttribution
    ) {
        // Manifest truncation observability: the row count read hitting the cap = older active entries outside the window are still truncated
        // (a scale assumption hitting its limit). Log once on entering the truncated state, reset on leaving — no per-tick log spam.
        if truncated && !hasLoggedManifestTruncation {
            hasLoggedManifestTruncation = true
            SlashVibeLog.log(
                "codexThreadsIndex manifest truncated to \(Self.deliveredRowsLimit) rows",
                category: .agent,
                level: .info
            )
        } else if !truncated {
            hasLoggedManifestTruncation = false
        }

        var seenThreadIDs = Set<String>()
        for row in rows {
            var row = row
            // `rollout_path` outlives the file: Codex compresses an idle rollout to `<rollout>.jsonl.zst` and keeps the `.jsonl` path in the
            // table. A path that is not on disk is no record to follow, so the entry goes out without one until the file is back.
            if let path = row.entry.recordPath, !fileManager.fileExists(atPath: path.path) {
                row.entry.recordPath = nil
            }
            seenThreadIDs.insert(row.entry.sessionID.productSessionID)
            let threadID = row.entry.sessionID.productSessionID
            let previous = snapshotByThreadID[threadID]
            if previous == nil {
                // Discovery diagnostics (aligned with Claude registry source registry.discover — the manifest path
                // needs readable discovery log points, and the three-state smoke test cannot rely on screenshots alone).
                SlashVibeLog.log(
                    "threads.discover session=\(threadID) via=\(driver.rawValue)",
                    category: .agent,
                    level: .info
                )
            }
            if deliverUnchanged || previous != row {
                deliver(row.entry)
            }
            snapshotByThreadID[threadID] = row
        }
        // Rows vanished from the table (thread/delete): no tombstone can be sent, just clear the snapshot — the file side is wrapped up by
        // ingress's tail stream termination and over-age eviction.
        for threadID in snapshotByThreadID.keys where !seenThreadIDs.contains(threadID) {
            snapshotByThreadID[threadID] = nil
        }
    }

    /// Entry fan-out (isolated section): cancelled subscribers are removed in place (idempotent if onTermination is late).
    private func deliver(_ entry: SessionManifestEntry) {
        var terminated: [UUID] = []
        for (id, continuation) in entrySubscribers {
            if case .terminated = continuation.yield(entry) {
                terminated.append(id)
            }
        }
        for id in terminated {
            entrySubscribers[id] = nil
        }
    }

    /// Terminate all manifest subscription streams. Remove from the table first, then finish: the asynchronous removal task of onTermination may enter the actor
    /// concurrently with this traversal.
    private func finishEntrySubscribers() {
        let doomed = Array(entrySubscribers.values)
        entrySubscribers.removeAll()
        for continuation in doomed {
            continuation.finish()
        }
    }

    /// Explicit drift reporting: an error log (visible on site) + terminating the manifest stream (consumers wrap up deterministically,
    /// not confused with an "empty manifest"). Reported only once per run.
    private func reportDrift(_ detail: String) {
        SlashVibeLog.log(
            "codexThreadsIndex drift: \(detail)",
            category: .agent,
            level: .error
        )
        guard !hasReportedDrift else { return }
        hasReportedDrift = true
        finishEntrySubscribers()
    }

    private func takeConsumerTask() -> Task<Void, Never>? {
        let task = consumerTask
        consumerTask = nil
        isStarted = false
        return task
    }

    // MARK: - Read the database (outside the actor)

    /// Ordering of the subscription replay: activity time descending, missing values last (delivery order contract: newest first).
    private static func isNewer(_ lhs: Row, than rhs: Row) -> Bool {
        let lhsKey = (lhs.entry.lastActivityAt ?? .distantPast, lhs.entry.sessionID.productSessionID)
        let rhsKey = (rhs.entry.lastActivityAt ?? .distantPast, rhs.entry.sessionID.productSessionID)
        return lhsKey > rhsKey
    }

    /// The state database with the highest version number (`state_<schemaVersion>.sqlite`); directory missing / no match
    /// returns nil (Codex not installed / not initialized — not treated as an error, equivalent to an empty manifest). Directory enumeration is
    /// microsecond-level small IO and stays in the isolated section; only heavy IO (the SQLite SELECT) leaves the actor.
    private func resolveLatestDatabaseURL() -> URL? {
        guard let names = try? fileManager.contentsOfDirectory(atPath: codexHomeURL.path) else {
            return nil
        }
        let versioned: [(version: Int, name: String)] = names.compactMap { name in
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite"),
                  let version = Int(name.dropFirst("state_".count).dropLast(".sqlite".count)) else {
                return nil
            }
            return (version, name)
        }
        guard let latest = versioned.max(by: { $0.version < $1.version }) else { return nil }
        return codexHomeURL.appendingPathComponent(latest.name, isDirectory: false)
    }

    /// Whether the path name is the state database itself or a sidecar.
    static func isStateDatabasePath(_ fileName: String) -> Bool {
        guard fileName.hasPrefix("state_") else { return false }
        for suffix in [".sqlite", ".sqlite-wal", ".sqlite-shm"] where fileName.hasSuffix(suffix) {
            let versionPart = fileName.dropFirst("state_".count)
                .dropLast(suffix.count)
            return versionPart.allSatisfy(\.isNumber) && !versionPart.isEmpty
        }
        return false
    }

    /// Open + schema validation + full SELECT. Failures fall into two kinds: schema drift (table / dependent column
    /// missing) = terminal; open failure and SQL interruption = transient read failure (error log written, that round
    /// skipped).
    private nonisolated static func readOutcome(
        databaseURL: URL
    ) async -> ReadOutcome {
        var connection: OpaquePointer?
        let openResult = sqlite3_open_v2(
            databaseURL.path, &connection,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil
        )
        guard openResult == SQLITE_OK, let connection else {
            let detail = String(cString: sqlite3_errstr(openResult))
            if let connection { sqlite3_close(connection) }
            logReadFailure("cannot open \(databaseURL.lastPathComponent): \(detail)")
            return .transientFailure
        }
        defer { sqlite3_close(connection) }
        sqlite3_busy_timeout(connection, 100)

        switch validateSchema(connection, databaseURL: databaseURL) {
        case .drift(let detail):
            return .drift(detail)
        case .transientFailure:
            return .transientFailure
        case .ok:
            break
        }

        // Sorting by the bare column uses codex's own index `idx_threads_recency_at_ms` (an expression sort would make
        // SQLite abandon the index and degrade to a full table sort); top-N truncates the manifest — the 24h discovery window needs only
        // the latest rows, and older rows (including historical-schema rows with recency_at_ms=0) enter neither the stream, nor the
        // cache, nor the diff.
        let query = """
        SELECT id, rollout_path, COALESCE(NULLIF(TRIM(name), ''), NULLIF(TRIM(title), '')), \
        cwd, archived, recency_at_ms, recency_at, created_at, originator, thread_source \
        FROM threads \
        ORDER BY recency_at_ms DESC \
        LIMIT \(deliveredRowsLimit);
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK else {
            logReadFailure("cannot prepare threads SELECT on \(databaseURL.lastPathComponent)")
            return .transientFailure
        }
        defer { sqlite3_finalize(statement) }

        var rows: [Row] = []
        var steppedRows = 0
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            steppedRows += 1
            // Fetch column values first, then branch: skipped rows (empty id / subagent) must also reach the trailing step —
            // a continue that does not advance step would loop forever on the same row.
            let idText = sqlite3_column_text(statement, 0)
            let threadSource = sqlite3_column_text(statement, 9).map { String(cString: $0) }
            // Child-thread kinds are not delivered (they belong to the parent session and do not create a separate card).
            let hidden = threadSource.map { hiddenThreadSources.contains($0) } ?? false
            if let idText, !hidden {
                let threadID = String(cString: idText)
                let rolloutPath = sqlite3_column_text(statement, 1).map { String(cString: $0) }
                let title = sqlite3_column_text(statement, 2).map { String(cString: $0) }
                    .flatMap(normalized)
                let cwd = sqlite3_column_text(statement, 3).map { String(cString: $0) }
                let archived = sqlite3_column_int64(statement, 4) != 0
                // Activity time = threads.recency: codex advances it only at the real turn start
                // (provable by line-for-line equality with thread_turns.started_at in the local thread_history database);
                // when a thread is loaded (GUI reopen restore / sidebar preload / deep link) only
                // thread_settings_applied / turn_context are appended and updated_at and the
                // rollout mtime are refreshed, while recency is untouched — a load touch does not change the activity criterion, so this source
                // does not read updated_at.
                let activityMS = sqlite3_column_int64(statement, 5)
                let activitySeconds = sqlite3_column_int64(statement, 6)
                let activity: Date? = activityMS > 0
                    ? Date(timeIntervalSince1970: TimeInterval(activityMS) / 1_000)
                    : (activitySeconds > 0 ? Date(timeIntervalSince1970: TimeInterval(activitySeconds)) : nil)
                let createdAt: Date? = {
                    let ms = sqlite3_column_int64(statement, 7) * 1_000
                    return ms > 0 ? Date(timeIntervalSince1970: TimeInterval(ms) / 1_000) : nil
                }()
                let originator = sqlite3_column_text(statement, 8).map { String(cString: $0) }

                rows.append(Row(
                    entry: SessionManifestEntry(
                        sessionID: SessionID(product: .codex, productSessionID: threadID),
                        title: title,
                        lastActivityAt: activity,
                        recordPath: rolloutPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) },
                        isArchived: archived
                    ),
                    facts: ThreadFacts(
                        cwd: cwd.flatMap { $0.isEmpty ? nil : $0 },
                        createdAt: createdAt,
                        originator: originator,
                        threadSource: threadSource
                    )
                ))
            }
            stepResult = sqlite3_step(statement)
        }
        // When BUSY / CORRUPT and similar interrupts occur, only partial rows have been read — treating them as a full diff would wrongly clear the snapshot,
        // so discard the whole round and re-read on the next tick.
        guard stepResult == SQLITE_DONE else {
            logReadFailure(
                "threads SELECT interrupted on \(databaseURL.lastPathComponent): result \(stepResult)")
            return .transientFailure
        }
        return .rows(rows, truncated: steppedRows >= deliveredRowsLimit)
    }

    /// schema validation: the threads table and dependent columns must all be present before reading.
    private nonisolated static func validateSchema(
        _ connection: OpaquePointer,
        databaseURL: URL
    ) -> SchemaCheck {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            connection, "PRAGMA table_info(threads);", -1, &statement, nil
        ) == SQLITE_OK else {
            logReadFailure("cannot prepare table_info on \(databaseURL.lastPathComponent)")
            return .transientFailure
        }
        defer { sqlite3_finalize(statement) }

        var columns: Set<String> = []
        var stepResult = sqlite3_step(statement)
        while stepResult == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) {
                columns.insert(String(cString: name))
            }
            stepResult = sqlite3_step(statement)
        }
        guard stepResult == SQLITE_DONE else {
            logReadFailure("table_info interrupted on \(databaseURL.lastPathComponent)")
            return .transientFailure
        }

        guard !columns.isEmpty else {
            return .drift("threads table missing on \(databaseURL.lastPathComponent)")
        }
        let missing = requiredColumns.subtracting(columns)
        guard missing.isEmpty else {
            return .drift("threads schema drift on \(databaseURL.lastPathComponent): missing columns \(missing.sorted().joined(separator: ", "))")
        }
        return .ok
    }

    /// Transient read failure: the error log is visible and the manifest stream stays alive — retry on the next tick (FSEvents / TTL).
    private nonisolated static func logReadFailure(_ detail: String) {
        SlashVibeLog.log(
            "codexThreadsIndex read failure: \(detail)",
            category: .agent,
            level: .error
        )
    }

    /// Title whitespace collapse: all-whitespace = no title.
    private static func normalized(_ raw: String) -> String? {
        let title = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return title.isEmpty ? nil : title
    }
}
