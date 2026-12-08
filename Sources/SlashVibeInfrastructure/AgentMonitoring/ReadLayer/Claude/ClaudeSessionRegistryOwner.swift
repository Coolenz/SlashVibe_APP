import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// First-delivery attribution: the driving source through which a session entry first entered the manifest stream (for read-path diagnostics,
/// not part of the business contract).
enum RegistryDiscoveryAttribution: String, Sendable {
    /// Cold-start batch reconciliation of `start()`.
    case coldStart
    /// Reconciliation triggered by an FSEvents event.
    case event
    /// Periodic reconciliation of the tick engine (TTL).
    case ttl
}

/// Read-path diagnostic snapshot. Answers two questions: which driving path a new discovery came from; whether the event path is currently
/// suspected to be degraded. Consumers are the dev log and tests; the business stream does not depend on this type.
struct ClaudeRegistryReadDiagnostics: Sendable, Equatable {
    /// Cumulative count of first deliveries per driving path.
    var attributionCounts: [RegistryDiscoveryAttribution: Int]
    /// Number of completed full re-reads (counting only reads with the registry available), used by the cold-start baseline judgment.
    var readCount: Int
    /// Arrival time of the most recent FSEvents event batch; `nil` = no event received since the stream was built.
    var lastEventReceivedAt: Date?
    /// Event path suspected degraded: two consecutive TTL reconciliations saw "registry changed but zero events arrived".
    var isEventPathSuspected: Bool
}

/// Claude registry source (design/read-layer.md "Unified read layer"):
/// the read owner of `~/.claude/sessions/<pid>.json`, conforming to the manifest snapshot stream
/// (`SessionManifestSource`) — the sole signal source for CLI runtime discovery
/// (discovery routing table: CLI (runtime) = registry FSEvents + TTL).
///
/// **Delivery semantics**: entries = live CLI sessions that pass the holding judgment (`ClaudeSessionHolding`: interactive entrypoint ∧ live
/// pid ∧ same process instance — the same answer as anchor derivation and liveness evidence);
/// `recordPath` = the derived existing transcript path (a one-hop mapping of the registry `cwd`), `title`
/// = the registry `name` (when missing, the consumer fills it from transcript meta), `lastActivityAt` =
/// `updatedAt ?? startedAt`. No tombstones: a registry entry vanishing (process exit) produces no delivery,
/// card retirement goes through liveness miss — discovery only grows and never retracts.
///
/// **Driving**: FSEvents (triggered as soon as a session starts / state is written) + TTL snapshot reconciliation (engine 10s,
/// covering FSEvents dropped events and holding re-validation of SIGKILL orphan entries). SIGKILL orphan entries are
/// filtered at the holding judgment and do not enter the manifest.
///
/// **Concurrency model (actor fan-out exemplar `CodexThreadsIndexOwner`)**: reading the registry
/// (directory scan + per-file JSON parse) runs in nonisolated async static methods and does not occupy the
/// actor thread; holding judgment + diff + fan-out complete atomically in an isolated section with no await;
/// `onTermination` only creates a Task; termination goes through an explicit `shutdown()`. Concurrent reconciliation (a TTL tick and an
/// FSEvents event arriving together) is merged via `isReconciling` — a merged-away trigger is backstopped by the next
/// TTL tick or the next FSEvents event.
///
/// **Read-path diagnostics** (output via `SlashVibeLog` category `.agent`, see
/// `ClaudeRegistryReadDiagnostics`): the first delivery of each session is attributed by driving path;
/// TTL reconciliation does differential arbitration — if the registry fingerprint (full entry contents) changed yet zero events
/// arrived for two consecutive ticks, the event path is judged suspected degraded (warning), and event arrival again records recovery. Diagnostics only observe;
/// the only place that changes delivery behavior is DirectoryEventWatcher merging MustScanSubDirs into the full
/// reconciliation trigger.
///
/// **Registry missing or unreadable** (`AgentRead`): no delivery, and CLI discovery narrows as a whole; the GUI store branch is
/// unaffected. A missing registry is the steady state of a machine where no CLI session has written one. An unreadable one is
/// logged once per reason.
public actor ClaudeSessionRegistryOwner: SessionManifestSourceOwner {

    /// Manifest subscribers: one independent stream per consumer, with `onTermination` removing asynchronously (idempotent).
    private var entrySubscribers: [UUID: AsyncStream<SessionManifestEntry>.Continuation] = [:]

    private let reader: ClaudeSessionRegistryReader
    private let projectsRootURL: URL
    private let fileManager: FileManager
    private let watcher: DirectoryEventWatcher
    /// Live process set and kernel start time (cross-validation inputs of the holding judgment; Composition injects
    /// `ClaudeProcessDetector` / `ProcessStartTime`, and tests inject fakes).
    private let livePIDs: @Sendable () -> [Int32]
    private let processStartTime: @Sendable (pid_t) -> Date?
    private var consumerTask: Task<Void, Never>?
    private var isStarted = false
    private var isStopped = false
    /// Reconciliation merge edge: set while a registry read is in progress, reset after the read + apply completes.
    private var isReconciling = false

    // Read-path diagnostic state.
    private var firstAttributionBySession: [String: RegistryDiscoveryAttribution] = [:]
    private var attributionCounts: [RegistryDiscoveryAttribution: Int] = [:]
    private var readCount = 0
    private var lastEventReceivedAt: Date?
    /// The most recent registry read (`AgentRead`); its entries are raw and sorted.
    private var lastRead: AgentRead<[ClaudeSessionRegistryEntry]> = .notRead
    /// The unreadable reason already in the log (see `AgentRead.logUnreadable`).
    private var loggedUnreadableReason: String?
    /// An event has arrived and has not yet been digested by a successful read. In the normal path it is set and cleared within the first apply round after `reconcileFromEvent`;
    /// it survives to the next TTL tick only when the registry read fails at event arrival (early return,
    /// clearing skipped), preventing a stale fingerprint from before unavailability from causing a false degradation judgment.
    private var eventArrivedSinceLastRead = false
    private var suspectRunLength = 0
    private var isEventPathSuspected = false

    /// Values already reported by drift observation (entrypoint / kind / version), each value reported once.
    private var reportedDrift: Set<String> = []

    /// Calibrated value domain of entrypoint (extracted from the claude 2.1.308 binary: the union of the entry-mapping switch,
    /// the attended allowlist and the resume mask set; full record in design/agents/claude.md "Headless
    /// entry filter"). Entries outside the domain are still let through, but an instrumentation warning is raised — value-domain drift means the filtering
    /// calibration lags upstream, and the extractor must be rerun to verify.
    private static let calibratedEntrypoints: Set<String> = [
        "cli", "claude-desktop", "claude-desktop-3p", "claude-vscode",
        "local-agent", "local_agent", "sdk-cli", "sdk-ts", "sdk-py", "mcp",
        "claude-code-github-action", "remote", "remote_baku", "remote_cowork",
        "remote_cowork_trigger", "remote_desktop", "remote_mobile",
        "remote_projects", "remote_trigger", "ssh-remote", "claude-in-slack",
        "claude_in_slack", "claude-in-teams", "claude-coworker",
        "claude-coworker-terminal",
    ]

    /// Calibrated value domain of kind (the validation array of the claude 2.1.308 registry writer; same source as above).
    private static let calibratedKinds: Set<String> = [
        "interactive", "bg", "daemon", "daemon-worker",
    ]

    public init(
        directoryURL: URL = AgentMonitorPaths.claudeSessionsRegistryDirectoryURL(),
        projectsRootURL: URL = AgentMonitorPaths.claudeProjectsDirectoryURL(),
        fileManager: FileManager = .default,
        watcherLatency: TimeInterval = 0.5,
        livePIDs: @escaping @Sendable () -> [Int32],
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { ProcessStartTime.forPID($0) }
    ) {
        self.reader = ClaudeSessionRegistryReader(
            directoryURL: directoryURL,
            fileManager: fileManager
        )
        self.projectsRootURL = projectsRootURL
        self.fileManager = fileManager
        self.livePIDs = livePIDs
        self.processStartTime = processStartTime
        self.watcher = DirectoryEventWatcher(rootURL: directoryURL, latency: watcherLatency)
    }

    /// Subscribe to the manifest stream: each call returns an independent new stream and replays the full in-memory snapshot (currently registered entries go through
    /// the same holding judgment, with `livePIDs` fetched fresh — the stream delivery surface must be a filtered set) — resubscription does not
    /// depend on the next TTL tick. After the terminal state, subscription terminates immediately.
    public func makeEntriesStream() -> AsyncStream<SessionManifestEntry> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: SessionManifestEntry.self,
            bufferingPolicy: .bufferingNewest(256)
        )
        if isStopped {
            continuation.finish()
            return stream
        }
        if let rawEntries = lastRead.value {
            let livePIDSet = Set(livePIDs())
            for entry in rawEntries
            where Self.isHeld(entry, livePIDSet: livePIDSet, processStartTime: processStartTime) {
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

    /// Start: cold-start batch delivery (all current live CLI sessions) → start FSEvents consumption.
    /// Cold-start reconciliation runs in the consumer task — it includes the `livePIDs` process probe (spawning pgrep),
    /// which must not land on the `activate()` caller thread (often the main thread). Each activation round resubscribes to the event stream:
    /// cancelling the previous consumer task only terminates its own subscription. Create the consumer task first, then
    /// `watcher.activate()` (assembly-order constraint, design/mechanisms.md "Startup, pause and exit": start the stream's consumer first, then activate the producer).
    public func activate() {
        if isStopped {
            preconditionFailure("activate() after shutdown(): manifest source has terminated and cannot be revived")
        }
        guard !isStarted else { return }
        isStarted = true

        let watcher = self.watcher
        consumerTask = Task { [weak self] in
            await self?.reconcile(driver: .coldStart)
            for await _ in watcher.makeEventsStream() {
                await self?.reconcileFromEvent()
            }
        }
        watcher.activate()
    }

    /// TTL reconciliation (engine 10s wake): full re-read + holding re-validation + delivery.
    public func reconcile() async {
        await reconcile(driver: .ttl)
    }

    /// Gate deactivated: stop FSEvents and event consumption, keep the stream for reuse on reactivation.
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

    /// Current read-path diagnostic snapshot (for dev diagnostics and tests).
    var readDiagnostics: ClaudeRegistryReadDiagnostics {
        ClaudeRegistryReadDiagnostics(
            attributionCounts: attributionCounts,
            readCount: readCount,
            lastEventReceivedAt: lastEventReceivedAt,
            isEventPathSuspected: isEventPathSuspected
        )
    }

    /// Snapshot of the registry's **raw entries**, with how the read ended — the read surface of liveness evidence and anchor derivation
    /// (snapshot port; consumers do not read the disk directly). Entries have not passed the holding judgment (it needs
    /// a fresh livePIDs each round to re-judge, and the judgment stays with the consumer); freshness = FSEvents event-driven
    /// (the registry file is written at every turn boundary) + 10s TTL fallback. Before the first cold-start reconciliation the read is
    /// `notRead`; a missing or unreadable registry carries no entries.
    public func rawSnapshot() -> AgentRead<[ClaudeSessionRegistryEntry]> {
        lastRead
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

    // MARK: - Reconciliation

    private func reconcileFromEvent() async {
        guard isStarted, !isStopped else { return }
        lastEventReceivedAt = Date()
        eventArrivedSinceLastRead = true
        await reconcile(driver: .event)
    }

    private func reconcile(driver: RegistryDiscoveryAttribution) async {
        guard isStarted, !isStopped else { return }
        guard !isReconciling else { return }
        isReconciling = true
        defer { isReconciling = false }

        let read = await Self.readRegistry(reader)
        apply(read, driver: driver)
    }

    /// Diff + holding judgment + delivery + read-path diagnostics (isolated section, no await in the call chain). `lastRead` keeps the
    /// previous entries until the TTL arbitration has compared against them.
    private func apply(
        _ read: AgentRead<[ClaudeSessionRegistryEntry]>,
        driver: RegistryDiscoveryAttribution
    ) {
        read.logUnreadable(into: &loggedUnreadableReason, source: "claudeRegistry")
        guard let entries = read.value else {
            lastRead = read
            return
        }

        let sortedEntries = entries.sorted {
            $0.pid != $1.pid ? $0.pid < $1.pid : $0.productSessionID < $1.productSessionID
        }
        switch driver {
        case .ttl:
            arbitrateEventPath(rawEntries: sortedEntries)
        case .coldStart, .event:
            // The event path has arrived on its own (or the stream was rebuilt): the suspected state is cleared.
            if isEventPathSuspected {
                isEventPathSuspected = false
                SlashVibeLog.log(
                    "registry.event-path recovered",
                    category: .agent,
                    level: .info
                )
            }
            suspectRunLength = 0
        }
        lastRead = .read(sortedEntries)
        eventArrivedSinceLastRead = false
        readCount += 1
        logDriftIfNeeded(in: entries)

        let livePIDSet = Set(livePIDs())
        var deliveredSessions = Set<String>()
        for entry in entries {
            guard Self.isHeld(
                entry, livePIDSet: livePIDSet, processStartTime: processStartTime
            ) else { continue }
            deliveredSessions.insert(entry.productSessionID)
            if firstAttributionBySession[entry.productSessionID] == nil {
                firstAttributionBySession[entry.productSessionID] = driver
                attributionCounts[driver, default: 0] += 1
                SlashVibeLog.log(
                    "registry.discover session=\(entry.productSessionID) via=\(driver.rawValue)",
                    category: .agent,
                    level: .info
                )
            }
            deliver(manifestEntry(for: entry))
        }
        // The attribution map keeps only currently registered sessions (bounded); the counts keep cumulative values. A rebuilt session entry
        // (reappearing after vanishing) is counted as first discovery again, which is acceptable in diagnostic semantics.
        firstAttributionBySession = firstAttributionBySession.filter {
            deliveredSessions.contains($0.key)
        }
    }

    /// Holding judgment (the sole criterion of the delivery surface: shared by reconcile and subscription replay).
    private static func isHeld(
        _ entry: ClaudeSessionRegistryEntry,
        livePIDSet: Set<Int32>,
        processStartTime: @Sendable (pid_t) -> Date?
    ) -> Bool {
        ClaudeSessionHolding.isInteractive(entry)
            && livePIDSet.contains(entry.pid)
            && ClaudeSessionHolding.isSameProcessGeneration(entry, processStartTime: processStartTime)
    }

    /// Drift observation (isolated section, no IO): entrypoint / kind outside the calibrated value domain → warning
    /// (the entry is still let through under the blacklist policy, and the warning prompts recalibration); each new version value → info
    /// (a new CLI version is on the scene and the judgment-logic calibration needs re-checking). Each value reported once.
    private func logDriftIfNeeded(in entries: [ClaudeSessionRegistryEntry]) {
        for entry in entries {
            if let entrypoint = entry.entrypoint,
               !Self.calibratedEntrypoints.contains(entrypoint),
               reportedDrift.insert("entrypoint:\(entrypoint)").inserted {
                SlashVibeLog.log(
                    "registry.drift unknown entrypoint=\(entrypoint) (admitted; recalibrate filter domains)",
                    category: .agent,
                    level: .warning
                )
            }
            if let kind = entry.kind,
               !Self.calibratedKinds.contains(kind),
               reportedDrift.insert("kind:\(kind)").inserted {
                SlashVibeLog.log(
                    "registry.drift unknown kind=\(kind) (admitted; recalibrate filter domains)",
                    category: .agent,
                    level: .warning
                )
            }
            if let version = entry.version,
               reportedDrift.insert("version:\(version)").inserted {
                SlashVibeLog.log(
                    "registry.cli-version \(version) (re-verify session filter calibration)",
                    category: .agent,
                    level: .info
                )
            }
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

    /// Event-path arbitration on the TTL tick: the registry fingerprint (full entry contents) changed while zero
    /// events arrived since the last tick; if this holds for two consecutive ticks the event path is judged suspected degraded (the FSEvents trigger may have failed, discovery
    /// degrades to TTL cadence — functionality remains, latency capped at 10s, and a human needs to know). Registry silence
    /// (no change) does not constitute a judgment.
    private func arbitrateEventPath(rawEntries: [ClaudeSessionRegistryEntry]) {
        if eventArrivedSinceLastRead {
            if isEventPathSuspected {
                isEventPathSuspected = false
                SlashVibeLog.log(
                    "registry.event-path recovered",
                    category: .agent,
                    level: .info
                )
            }
            suspectRunLength = 0
            return
        }
        guard let last = lastRead.value, last != rawEntries else {
            suspectRunLength = 0
            return
        }
        suspectRunLength += 1
        guard suspectRunLength >= 2, !isEventPathSuspected else { return }
        isEventPathSuspected = true
        SlashVibeLog.log(
            "registry.event-path suspected degraded: registry changed across 2 ttl reconciles with zero fsevents",
            category: .agent,
            level: .warning
        )
    }

    private func manifestEntry(for entry: ClaudeSessionRegistryEntry) -> SessionManifestEntry {
        SessionManifestEntry(
            sessionID: SessionID(product: .claudeCode, productSessionID: entry.productSessionID),
            title: entry.name,
            lastActivityAt: entry.updatedAt ?? entry.startedAt,
            recordPath: ClaudeTranscriptLocator.existingTranscriptURL(
                cliSessionID: entry.productSessionID,
                cwd: entry.cwd,
                projectsRoot: projectsRootURL,
                fileManager: fileManager
            ),
            isArchived: false
        )
    }

    // MARK: - Read the registry (outside the actor)

    /// Directory scan + per-file JSON parse (an async nonisolated function runs on the global concurrent
    /// executor and does not occupy the actor thread).
    private nonisolated static func readRegistry(
        _ reader: ClaudeSessionRegistryReader
    ) async -> AgentRead<[ClaudeSessionRegistryEntry]> {
        reader.readEntries()
    }
}
