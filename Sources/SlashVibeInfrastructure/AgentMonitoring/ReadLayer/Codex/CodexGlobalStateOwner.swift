import Foundation
import SlashVibeDomain

/// Codex desktop global state source (design/read-layer.md section "A6 Unified read layer"):
/// the sole read owner of `~/.codex/.codex-global-state.json`, conforming to the viewed signal stream
/// (`SessionViewedSource`).
///
/// **Signal semantics**: `electron-thread-read-state-v1.unreadByIdentity` is the persisted source of truth
/// for Codex GUI unread marks. When the user views a session in the GUI (including switching between already opened sessions), the
/// thread id is removed from the list and the whole file rewritten immediately — the diff edge "previous round set − this round set" is
/// the read event. The IPC `thread-stream-following-changed` broadcast cannot serve as a viewed signal:
/// it reflects only membership changes of the GUI stream subscription set (first open / close of a session), and
/// viewing switches between already opened sessions produce zero frames (retest of the IPC semantics in design/read-layer.md "External Fact Conclusions").
///
/// **Baseline discipline**: the first read only builds the baseline without emitting events — viewing before SlashVibe started is meaningless for
/// unread synthesis; newly added unread emits no event — unread establishment goes through completion notifications, and unread synthesis belongs to the subscriber.
/// When the file disappears (Codex reset / uninstall) the baseline is cleared and retrained when it reappears.
/// The file has no view-time field, so `viewedAt` takes the SlashVibe observation time.
///
/// **Driving**: FSEvents (file-granularity events, triggered as soon as the GUI writes) + TTL reconciliation fallback (the engine
/// wakes `reconcile()` every 10s). stat-first: no read if the signature (mtime + size) is unchanged.
/// FSEvents has no single-file watching, and the watch root is the whole `~/.codex` tree — event batches are filtered by target file
/// path and watch root (high-frequency writes of rollout / threads WAL do not trigger reads).
///
/// **Parse failure**: if the structure is unrecognizable, skip this round, leave the baseline untouched, and record no signature — structural breakage
/// must self-heal by being re-readable every tick, at the cost of just one stat on an unchanged round.
///
/// **State unavailable** (file missing = Codex not installed / GUI never run): no events, keep watching
/// (FSEvents / TTL recovers once the file appears), and it is not treated as an error.
public actor CodexGlobalStateOwner: SessionViewedSource, MonitoringLifecycle, ManifestReconciliation {

    /// The viewed signal is a low-frequency one-shot event, and the buffer size is aligned with the viewed source family. The sole consumer
    /// (`SessionViewedFanout`) is resident and never cancels — keeping the single-stream shape.
    public nonisolated let viewed: AsyncStream<SessionViewedEvent>
    private let viewedContinuation: AsyncStream<SessionViewedEvent>.Continuation

    private let fileURL: URL
    private let watchRootURL: URL
    private let watcher: DirectoryEventWatcher
    /// The full unread set from the last successful parse; nil = no baseline yet (first read incomplete or file unavailable).
    private var unreadBaseline: Set<String>?
    private var lastReadSignature: FileSignature?
    private var consumerTask: Task<Void, Never>?
    private var isStarted = false
    private var isStopped = false
    /// Reconciliation merge edge: set while a file read is in progress, reset after the read + apply completes; a merged trigger is
    /// backstopped by the next TTL tick or the next FSEvents event.
    private var isReconciling = false

    public init(
        fileURL: URL = AgentMonitorPaths.codexGlobalStateFileURL(),
        watcherLatency: TimeInterval = 0.5
    ) {
        self.fileURL = fileURL
        self.watchRootURL = fileURL.deletingLastPathComponent()
        self.watcher = DirectoryEventWatcher(
            rootURL: watchRootURL,
            latency: watcherLatency
        )
        let (viewedStream, viewedContinuation) = AsyncStream.makeStream(
            of: SessionViewedEvent.self,
            bufferingPolicy: .bufferingNewest(64)
        )
        self.viewed = viewedStream
        self.viewedContinuation = viewedContinuation
    }

    /// File signature (stat-first criterion).
    private struct FileSignature: Equatable, Sendable {
        let modifiedAt: Date
        let size: Int
    }

    /// Result of one physical read (produced outside the actor, consumed in the isolated section).
    private enum ReadOutcome: Sendable {
        case unchanged
        case missing
        case malformed
        case unread(Set<String>)
    }

    /// Start: cold start builds the baseline → start FSEvents consumption. Idempotent; cannot be started again after the terminal state.
    /// Create the consumer task first, then `watcher.activate()` (assembly order constraint: start the stream's consumer first,
    /// then activate the producer). Each activation round resubscribes to the event stream: cancelling the previous consumer task only terminates
    /// its own subscription.
    public func activate() {
        if isStopped {
            preconditionFailure("activate() after shutdown(): global state source has terminated and cannot be revived")
        }
        guard !isStarted else { return }
        isStarted = true
        let watcher = self.watcher
        consumerTask = Task { [weak self] in
            await self?.runReconcile()
            for await changedPaths in watcher.makeEventsStream() {
                await self?.handleChangedPaths(changedPaths)
            }
        }
        watcher.activate()
    }

    /// TTL reconciliation (engine 10s wake): re-read the file, diff the read edge. FSEvents dropped events are backstopped by
    /// this tick; viewing changes during gate deactivation are re-emitted in the first reconciliation after recovery (a late edge
    /// is legitimate).
    public func reconcile() async {
        guard isStarted, !isStopped else { return }
        await runReconcile()
    }

    /// Gate deactivated: stop FSEvents and event consumption, keep the baseline and stream for reuse on reactivation.
    public func deactivate() async {
        let task = takeConsumerTask()
        watcher.deactivate()
        task?.cancel()
        await task?.value
    }

    /// Process exit path: permanently end the viewed stream.
    public func shutdown() async {
        await deactivate()
        guard !isStopped else { return }
        isStopped = true
        watcher.shutdown()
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

    /// FSEvents batch handling: filter by target file name (FSEvents delivers normalized absolute paths
    /// (such as `/private/var/...`) that may differ in form from the path passed at construction, so full-path equality
    /// would miss the whole batch; file-name matching is the same as the threads index source). A same-name file in a subdirectory causes at most
    /// one extra stat — zero reads if the signature is unchanged. The full-reconciliation signals of the watch root itself (WatchRoot /
    /// MustScanSubDirs) are backstopped by the TTL tick.
    private func handleChangedPaths(_ paths: [URL]) async {
        guard isStarted, !isStopped else { return }
        let targetFileName = fileURL.lastPathComponent
        guard paths.contains(where: { $0.lastPathComponent == targetFileName }) else { return }
        await runReconcile()
    }

    /// One reconciliation round: read the file (outside the actor) → record the signature → apply the diff (isolated section with no await).
    /// A concurrent trigger arriving during a read is merged directly.
    private func runReconcile() async {
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }

        let (signature, outcome) = await Self.readUnreadState(
            fileURL: fileURL,
            lastSignature: lastReadSignature
        )
        lastReadSignature = signature
        applyOutcome(outcome, observedAt: Date())
    }

    /// Diff apply (isolated section, no await in the call chain).
    private func applyOutcome(_ outcome: ReadOutcome, observedAt: Date) {
        switch outcome {
        case .unchanged:
            return
        case .missing:
            unreadBaseline = nil
        case .malformed:
            // Schema drift keeps hitting this branch (structural breakage stays re-read every tick to self-heal);
            // this log is the only on-site clue when the viewed signal dies silently.
            SlashVibeLog.log(
                "codex global-state malformed: electron-thread-read-state-v1 unrecognized, baseline kept",
                category: .agent,
                level: .debug
            )
        case .unread(let current):
            guard let baseline = unreadBaseline else {
                unreadBaseline = current
                return
            }
            unreadBaseline = current
            emitViewed(baseline.subtracting(current), observedAt: observedAt)
        }
    }

    /// Read-edge fan-out (isolated section). The set is unordered; delivering sorted by id keeps logs and tests predictable.
    private func emitViewed(_ threadIDs: Set<String>, observedAt: Date) {
        guard !threadIDs.isEmpty else { return }
        for threadID in threadIDs.sorted() {
            viewedContinuation.yield(SessionViewedEvent(
                sessionID: SessionID(product: .codex, productSessionID: threadID),
                viewedAt: observedAt
            ))
            SlashVibeLog.log(
                "viewed session=codex/\(String(threadID.prefix(12))) source=globalState",
                category: .agent,
                level: .debug
            )
        }
    }

    // MARK: - Read the file (outside the actor)

    /// stat-first: zero reads if the signature is unchanged. A read failure is handled as file vanished; a parse failure records no signature
    /// (structural breakage must stay re-readable every tick). `FileManager.default` is thread-safe,
    /// and reads outside the actor use it directly.
    private nonisolated static func readUnreadState(
        fileURL: URL,
        lastSignature: FileSignature?
    ) async -> (signature: FileSignature?, outcome: ReadOutcome) {
        let fileManager = FileManager.default
        guard
            let attributes = try? fileManager.attributesOfItem(atPath: fileURL.path),
            let modifiedAt = attributes[.modificationDate] as? Date,
            let fileSize = attributes[.size] as? Int
        else { return (nil, .missing) }
        let signature = FileSignature(modifiedAt: modifiedAt, size: fileSize)
        if signature == lastSignature { return (lastSignature, .unchanged) }
        guard let data = fileManager.contents(atPath: fileURL.path) else {
            return (nil, .missing)
        }
        guard let unread = CodexGlobalStateParser.unreadThreadIDs(from: data) else {
            return (nil, .malformed)
        }
        return (signature, .unread(unread))
    }
}
