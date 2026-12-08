import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Claude GUI store source (design/read-layer.md "Unified read layer"):
/// the sole read owner of `~/Library/Application Support/Claude-3p/claude-code-sessions`,
/// conforming to the manifest snapshot stream (`SessionManifestSource`) + viewed signal stream
/// (`SessionViewedSource`) — the landing point of one physical read, many derivations.
///
/// **Driving**: FSEvents (file-granularity events, triggered as soon as the GUI writes the store) + TTL snapshot reconciliation (the engine
/// wakes `reconcile()` every 10s, covering FSEvents dropped events, rediscovery when the GUI opens later, and archive-bit
/// changes). The driving mode only decides when to read; the deliverable is always an entry snapshot.
///
/// **Concurrency model (actor fan-out exemplar `CodexThreadsIndexOwner`)**: reading the GUI store
/// (directory scan + per-file JSON parse) runs in nonisolated async static methods and does not occupy the
/// actor thread; manifest truncation + diff + fan-out complete atomically in an isolated section with no await;
/// `onTermination` only creates a Task; termination goes through an explicit `shutdown()`. Concurrent reconciliation (a TTL tick and an
/// FSEvents event arriving together) is merged via `isReconciling` — a merged-away trigger is backstopped by the next TTL tick
/// or the next FSEvents event.
///
/// **Manifest semantics**: cold-start batch, event increments, and TTL full reconciliation are all consumed by this owner;
/// entries are idempotent, last-writer-wins, with no tombstones — archiving (`isArchived`) is the only removal signal,
/// and a hard-deleted GUI store file produces no delivery (card retirement goes through liveness absence). **Manifest bound**:
/// delivery is truncated to top-N by activity time descending (`AgentMonitorConstants.manifestLimit`),
/// keyed the same as the admission window — qualifying entries in the window ⊆ manifest; a log is written when truncation hits the cap (a scale assumption hitting
/// its limit becomes visible). `recordPath` = the derived existing transcript path (`cwd` munge + existence
/// check, see `ClaudeTranscriptLocator`), and nil for no transcript (GUI-only session).
/// TTL reconciliation redelivers unchanged entries — consumers handle it idempotently and use it to re-evaluate the gate (the GUI
/// opened-later scenario).
///
/// **Viewed signal**: `lastFocusedAt` = the session interaction stamp, written only on navigation entry (finalized by yellow-dot recording
/// calibration); viewed = any change (isomorphic to the GUI, zero over-clearing), and the first observation only builds the
/// baseline without emitting an event — viewing before SlashVibe started is meaningless for unread synthesis. Archived / vanished sessions
/// have their baseline removed. The upper level does not synthesize hasUnread; the lower level subscribes through this port.
///
/// **Store missing or unreadable** (`AgentRead`): delivers no entries and keeps watching, so the read recovers once the directory
/// appears or opens (WatchRoot / TTL). A missing store is the steady state of a desktop app that has opened no Code session; an
/// unreadable one is logged once per reason. Neither is an error.
public actor ClaudeGUISessionStoreOwner: SessionManifestSourceOwner, SessionViewedSource {

    /// Manifest subscribers: one independent stream per consumer, with `onTermination` removing asynchronously (idempotent).
    private var entrySubscribers: [UUID: AsyncStream<SessionManifestEntry>.Continuation] = [:]
    /// The viewed signal is a low-frequency one-shot event, and the buffer size is aligned with the viewed source family (`bufferingNewest(64)`).
    /// The sole consumer (`SessionViewedFanout`) is resident and never cancels — keeping the single-stream shape.
    public nonisolated let viewed: AsyncStream<SessionViewedEvent>
    private let viewedContinuation: AsyncStream<SessionViewedEvent>.Continuation

    private let reader: ClaudeCodeGUISessionStoreReader
    private let projectsRootURL: URL
    private let fileManager: FileManager
    private let watcher: DirectoryEventWatcher
    private var snapshotByCliSessionID: [String: ClaudeCodeGUISessionEntry] = [:]
    private var lastFocusedBaseline: [String: Date] = [:]
    /// The most recent store read (`AgentRead`), for the snapshot port.
    private var lastRead: AgentRead<[ClaudeCodeGUISessionEntry]> = .notRead
    /// The unreadable reason already in the log (see `AgentRead.logUnreadable`).
    private var loggedUnreadableReason: String?
    private var consumerTask: Task<Void, Never>?
    private var isStarted = false
    private var isStopped = false
    /// Reconciliation merge edge: set while a GUI store read is in progress, reset after the read + apply completes.
    private var isReconciling = false
    /// State edge of the manifest truncation log (log once on entering the truncated state, reset on leaving).
    private var hasLoggedManifestTruncation = false

    public init(
        directoryURL: URL,
        projectsRootURL: URL = AgentMonitorPaths.claudeProjectsDirectoryURL(),
        fileManager: FileManager = .default,
        watcherLatency: TimeInterval = 0.5
    ) {
        self.reader = ClaudeCodeGUISessionStoreReader(
            directoryURL: directoryURL,
            fileManager: fileManager
        )
        self.projectsRootURL = projectsRootURL
        self.fileManager = fileManager
        self.watcher = DirectoryEventWatcher(
            rootURL: directoryURL,
            latency: watcherLatency
        )
        let (viewedStream, viewedContinuation) = AsyncStream.makeStream(
            of: SessionViewedEvent.self,
            bufferingPolicy: .bufferingNewest(64)
        )
        self.viewed = viewedStream
        self.viewedContinuation = viewedContinuation
    }

    /// Subscribe to the manifest stream: each call returns an independent new stream and replays the full in-memory snapshot (activity time descending,
    /// same order as manifest selection) — resubscription does not depend on the next TTL tick; when the store is unavailable (including before the first cold-start
    /// reconciliation) the replay is empty. After the terminal state, subscription terminates immediately.
    public func makeEntriesStream() -> AsyncStream<SessionManifestEntry> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: SessionManifestEntry.self,
            bufferingPolicy: .bufferingNewest(1024)
        )
        if isStopped {
            continuation.finish()
            return stream
        }
        if lastRead.isRead {
            for entry in snapshotByCliSessionID.values.sorted(by: Self.isNewer) {
                continuation.yield(manifestEntry(for: entry))
            }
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

    /// Ordering of the subscription replay: activity time descending, missing values last (manifest selection order: newest first).
    private static func isNewer(
        _ lhs: ClaudeCodeGUISessionEntry,
        than rhs: ClaudeCodeGUISessionEntry
    ) -> Bool {
        let lhsKey = (lhs.lastActivityAt ?? .distantPast, lhs.cliSessionID)
        let rhsKey = (rhs.lastActivityAt ?? .distantPast, rhs.cliSessionID)
        return lhsKey > rhsKey
    }

    /// Start: cold-start batch delivery → build the viewed baseline → start FSEvents consumption.
    /// Idempotent; cannot be started again after the terminal state. Cold-start reconciliation runs in the consumer task — the full disk read and
    /// transcript existence check do not land on the caller thread. Each activation round resubscribes to the event stream: cancelling the previous
    /// consumer task only terminates its own subscription. Create the consumer task first, then `watcher.activate()`
    /// (assembly-order constraint, design/mechanisms.md "Startup, pause and exit": start the stream's consumer first, then activate the producer).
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

    private func reconcileColdStart() async {
        guard isStarted, !isStopped else { return }
        await runReconcile()
    }

    /// TTL reconciliation (engine 10s wake): full re-read, deliver entries, diff the viewed signal.
    /// FSEvents dropped events and rediscovery when the GUI opens later are both backstopped by this tick.
    public func reconcile() async {
        guard isStarted, !isStopped else { return }
        await runReconcile()
    }

    /// Gate deactivated: stop FSEvents and event consumption, keep the stream and snapshot baseline for reuse on reactivation.
    public func deactivate() async {
        let task = takeConsumerTask()
        watcher.deactivate()
        task?.cancel()
        await task?.value
    }

    /// Process exit path: permanently end the manifest and viewed streams.
    public func shutdown() async {
        await deactivate()
        guard !isStopped else { return }
        isStopped = true
        watcher.shutdown()
        finishEntrySubscribers()
        viewedContinuation.finish()
    }

    /// Take the event consumption task and reset the start state. `deactivate()` must take it first and then await —
    /// with the order reversed, the consumer task re-entering the actor during the await suspension would see a stale start state.
    private func takeConsumerTask() -> Task<Void, Never>? {
        let task = consumerTask
        consumerTask = nil
        isStarted = false
        return task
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

    /// GUI session cache entries (`local_*.json` parse results) — used by ingress's GUI-only tracking
    /// (the file path of mappedRolloutFiles) and the descriptor (title / cwd). Read from the snapshot
    /// cache, with zero duplicate IO.
    public func guiSessionEntry(forCliSessionID cliSessionID: String) -> ClaudeCodeGUISessionEntry? {
        snapshotByCliSessionID[cliSessionID]
    }

    /// Snapshot of the GUI session **in-manifest** entries (including archived, filtered by consumers as needed), with how the read
    /// ended — the read surface of liveness evidence and anchor derivation (snapshot port, no direct disk read). Freshness = FSEvents
    /// + 10s TTL fallback. Before the first cold-start reconciliation the read is `notRead`; a missing or unreadable store carries no
    /// entries.
    public func guiSnapshot() -> AgentRead<[ClaudeCodeGUISessionEntry]> {
        guard lastRead.isRead else { return lastRead }
        return .read(Array(snapshotByCliSessionID.values))
    }

    /// The read of several store roots in root order: entries are deduplicated by `cliSessionID` (the same session is not
    /// duplicated across stores, first come first served), and the whole is `read` if any root is. Otherwise the first state other
    /// than `missing` says why: some root has a list that cannot be read, or was not read yet. Roots that are all `missing` read as
    /// one missing root.
    public static func union(of owners: [ClaudeGUISessionStoreOwner]) async -> AgentRead<[ClaudeCodeGUISessionEntry]> {
        var seen = Set<String>()
        var entries: [ClaudeCodeGUISessionEntry] = []
        var isRead = false
        var unread: AgentRead<[ClaudeCodeGUISessionEntry]> = .missing
        for owner in owners {
            let read = await owner.guiSnapshot()
            if let readEntries = read.value {
                isRead = true
                for entry in readEntries where seen.insert(entry.cliSessionID).inserted {
                    entries.append(entry)
                }
            } else if unread == .missing, read != .missing {
                unread = read
            }
        }
        return isRead ? .read(entries) : unread
    }

    /// jump fire lookup: cliSessionId → GUI sessionId with the `local_` prefix stripped (a de-dup hit on the GUI in-memory key,
    /// see the same-named method's comment in the reader). Entry missing / archived / store not read → nil (the caller
    /// degrades to activating the app). Reads the snapshot cache, with zero duplicate IO.
    public func guiFireSessionID(forCliSessionID cliSessionID: String) -> String? {
        guard lastRead.isRead,
              let entry = snapshotByCliSessionID[cliSessionID],
              !entry.isArchived else { return nil }
        return ClaudeCodeGUISessionStoreReader.stripLocalPrefix(entry.sessionID)
    }

    // MARK: - Reconciliation

    /// FSEvents batch handling: file-granularity incremental re-read of `local_*.json`; when a directory-level
    /// change appears in the batch (account / org directory added or removed, watch root changed) it degrades to full reconciliation.
    private func handleChangedPaths(_ paths: [URL]) async {
        guard isStarted, !isStopped else { return }
        let localFiles = paths.filter {
            $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json"
        }
        guard localFiles.count == paths.count else {
            await runReconcile()
            return
        }
        let parsed = await Self.parseEntries(at: localFiles)
        applyIncrements(parsed)
    }

    /// One round of full reconciliation: read the GUI store (outside the actor) → apply (isolated section with no await). A concurrent trigger arriving
    /// while a read is in progress is merged directly — a merged-away trigger is backstopped by the next TTL tick or the next
    /// FSEvents event.
    private func runReconcile() async {
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }

        let snapshot = await Self.readAllSessions(reader)
        applyFullSnapshot(snapshot)
    }

    /// Full re-read + manifest truncation + delivery + baseline maintenance (isolated section, no await in the call chain). Manifest =
    /// top-N by activity time descending (`AgentMonitorConstants.manifestLimit`):
    /// the full on-disk set passes through only at the instant of reading, and older entries outside the window enter neither the stream nor the snapshot — this provides
    /// the memory bound.
    private func applyFullSnapshot(_ read: AgentRead<[ClaudeCodeGUISessionEntry]>) {
        lastRead = read
        read.logUnreadable(into: &loggedUnreadableReason, source: "claudeGuiStore")
        guard let readEntries = read.value else { return }

        let manifest = readEntries
            .sorted {
                let lhs = ($0.lastActivityAt ?? .distantPast, $0.cliSessionID)
                let rhs = ($1.lastActivityAt ?? .distantPast, $1.cliSessionID)
                return lhs > rhs
            }
            .prefix(AgentMonitorConstants.manifestLimit)
        logManifestTruncationIfNeeded(
            truncated: readEntries.count > AgentMonitorConstants.manifestLimit)

        var seenKeys = Set<String>()
        for entry in manifest {
            seenKeys.insert(entry.cliSessionID)
            deliverViewedDiff(current: entry)
            snapshotByCliSessionID[entry.cliSessionID] = entry
            deliver(manifestEntry(for: entry))
        }
        // Entries that vanished from the store or fell out of the manifest: no tombstone can be sent; clear the baseline to prevent stale values from misjudging later viewing.
        for key in snapshotByCliSessionID.keys where !seenKeys.contains(key) {
            snapshotByCliSessionID[key] = nil
            lastFocusedBaseline[key] = nil
        }
    }

    /// Single-file incremental apply (isolated section). A deleted / unparseable file is handled as vanished. When the manifest
    /// is full, a new entry competes by activity time and evicts the oldest member (eviction = snapshot removal, no tombstone);
    /// a stale entry that cannot get a slot is delivered instantly and then rejected by the 24h window gate, and the next reconciliation naturally drops it.
    private func applyIncrements(_ parsed: [(url: URL, entry: ClaudeCodeGUISessionEntry?)]) {
        for (url, entry) in parsed {
            guard let entry else {
                if let key = snapshotByCliSessionID.first(where: { $0.value.fileURL == url })?.key {
                    snapshotByCliSessionID[key] = nil
                    lastFocusedBaseline[key] = nil
                }
                continue
            }
            deliverViewedDiff(current: entry)
            snapshotByCliSessionID[entry.cliSessionID] = entry
            deliver(manifestEntry(for: entry))
            trimManifest()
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

    /// Eviction on bounded manifest insertion: when over the cap, keep the top-N by activity time descending (isolated section).
    private func trimManifest() {
        guard snapshotByCliSessionID.count > AgentMonitorConstants.manifestLimit else { return }
        let keep = Set(
            snapshotByCliSessionID.values
                .sorted {
                    let lhs = ($0.lastActivityAt ?? .distantPast, $0.cliSessionID)
                    let rhs = ($1.lastActivityAt ?? .distantPast, $1.cliSessionID)
                    return lhs > rhs
                }
                .prefix(AgentMonitorConstants.manifestLimit)
                .map(\.cliSessionID))
        for key in snapshotByCliSessionID.keys where !keep.contains(key) {
            snapshotByCliSessionID[key] = nil
            lastFocusedBaseline[key] = nil
        }
    }

    /// Manifest truncation observability: log once on entering the truncated state, reset on leaving — no per-tick log spam
    /// (isolated section).
    private func logManifestTruncationIfNeeded(truncated: Bool) {
        if truncated && !hasLoggedManifestTruncation {
            hasLoggedManifestTruncation = true
            SlashVibeLog.log(
                "claudeGuiStore manifest truncated to \(AgentMonitorConstants.manifestLimit) entries",
                category: .agent,
                level: .info
            )
        } else if !truncated {
            hasLoggedManifestTruncation = false
        }
    }

    /// `lastFocusedAt` diff: with an old baseline and a changed value → viewed event; otherwise only update the baseline.
    private func deliverViewedDiff(current: ClaudeCodeGUISessionEntry) {
        let key = current.cliSessionID
        defer {
            if let focused = current.lastFocusedAt {
                lastFocusedBaseline[key] = focused
            }
        }
        guard let focused = current.lastFocusedAt,
              let baseline = lastFocusedBaseline[key],
              focused != baseline else { return }
        let event = SessionViewedEvent(
            sessionID: SessionID(product: .claudeCode, productSessionID: key),
            viewedAt: focused
        )
        viewedContinuation.yield(event)
        SlashVibeLog.log(
            "viewed session=claudeCode/\(String(key.prefix(12))) source=guiStore",
            category: .agent,
            level: .debug
        )
    }

    private func manifestEntry(for entry: ClaudeCodeGUISessionEntry) -> SessionManifestEntry {
        SessionManifestEntry(
            sessionID: SessionID(product: .claudeCode, productSessionID: entry.cliSessionID),
            title: entry.title,
            lastActivityAt: entry.lastActivityAt,
            recordPath: ClaudeTranscriptLocator.existingTranscriptURL(
                cliSessionID: entry.cliSessionID,
                cwd: entry.cwd,
                projectsRoot: projectsRootURL,
                fileManager: fileManager
            ),
            isArchived: entry.isArchived
        )
    }

    // MARK: - Read the GUI store (outside the actor)

    /// Directory scan + per-file JSON parse (an async nonisolated function runs on the global concurrent
    /// executor and does not occupy the actor thread).
    private nonisolated static func readAllSessions(
        _ reader: ClaudeCodeGUISessionStoreReader
    ) async -> AgentRead<[ClaudeCodeGUISessionEntry]> {
        reader.readAllSessions()
    }

    /// Single-file parse on the event path (outside the actor). A parse failure / file deletion keeps the URL with nil,
    /// for the apply section to handle as vanished.
    private nonisolated static func parseEntries(
        at urls: [URL]
    ) async -> [(url: URL, entry: ClaudeCodeGUISessionEntry?)] {
        urls.map { url in (url, ClaudeCodeGUISessionStoreReader.parseEntry(at: url)) }
    }
}
