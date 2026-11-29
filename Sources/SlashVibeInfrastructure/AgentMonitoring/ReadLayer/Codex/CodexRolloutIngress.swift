import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Codex rollout ingress — per-provider serial owner (persisted integration).
///
/// Consumer of the manifest stream + line-increment stream, with no polling loop, directory-tree enumeration, or first-line re-read of its own:
/// - **Discovery** = subscribing to the threads persisted index source (`CodexThreadsIndexOwner`, driven by FSEvents +
///   TTL, covering GUI / CLI / cold start entirely — subagents are already filtered on the source side). The 24h window criterion
///   = the manifest `lastActivityAt` (threads.recency, the real turn start time); the rollout
///   file is only read for content and carries no time criterion.
/// - **Observation** = following the whole manifest: every gated session in the manifest subscribes to the tail pool (`FileTailSource`,
///   woken every 3s by the unified tick engine), with the start offset = reverse-locating the last turn start line
///   (replayed on discovery, the v3 reading). The tail scale is bounded by the manifest cap
///   (`AgentMonitorConstants.manifestLimit`), with no separate follow cap.
/// - **Eviction** = over-age goes through `evictStaleSessions` (woken every 10s by the engine); the archive bit (manifest
///   `isArchived`, the sole tombstone) and file disappearance (tail stream termination, including the compaction rename window)
///   go through session wrap-up.
///
/// The time criterion is unified to "real turn activity" across the whole chain: admission = manifest recency, renewal = the turn boundary lines
/// seen by tail, eviction = the max of the renewal value and the manifest value — load markers
/// (session context lines such as thread_settings_applied / turn_context) do not count as activity, and a dead
/// session cannot extend its life by a GUI reopen auto-restore. Known trade-off: a continuous long turn whose turn start falls outside the 24h window
/// is wrongly evicted, and the session is rediscovered at the next turn start (upgrade path: widen the renewal boundary set to
/// "boundary lines + in-turn event lines, excluding session context lines", see the known trade-offs section of design/codex.md).
///
/// Business semantics:
/// - **Admission gate** (providers.md pitfall D4): when all tools are off (no GUI ∧ no CLI window), nothing is discovered or
///   evicted — a persisted record alone cannot prove a session is alive. Below the gate there is still a session-level discovery predicate:
///   CLI mode (GUI off) tracks only files held by CLI windows; when the GUI is running all unarchived sessions are reachable.
/// - **Anchor**: window holding → terminal anchor (host resolution failure = heldWithoutAnchor, still bound to the terminal);
///   not held ∧ GUI running → GUI deep link (C2).
/// - resume/continue and compaction rename: when the same thread delivers a new `recordPath`, tail switches to the
///   new file (the old file stops being read, the session is not rebuilt); when a compaction rename makes the old path vanish, tail terminates first
///   and wraps up, and the new manifest path is rediscovered on arrival — the resume case (new file already exists) has no flicker,
///   while the compaction rename case has one card flicker (known behavior).
///
/// Conforms to `AgentObservationSource` (only the `batches` surface). Rendering policy (how many to show,
/// how to order) belongs to the presentation layer and does not enter this class.
public actor CodexRolloutIngress: PersistedSessionOwner {

    public let batches: AsyncStream<[AgentObservation]>
    private let batchesContinuation: AsyncStream<[AgentObservation]>.Continuation

    private let threadsIndex: CodexThreadsIndexOwner
    private let tailPool: FileTailPool
    private let rootURL: URL
    private let clock: @Sendable () -> Date
    /// 24h window criterion (single source of numeric semantics; a Codex manifest row missing the activity value = skipped, waiting for redelivery).
    private let admission: SessionFreshnessPolicy

    /// GUI-open signal (existence of the agent app process, injected by the App layer) — input of the reachability probe memo.
    private let appRunning: any AgentAppRunStateSource
    /// CLI window detection (the reachability signal for CLI mode only + terminal anchor derivation).
    private let cliWindowDetector: CodexCLIWindowDetector

    private var tracked: [String: TrackedRollout] = [:]
    /// Reachability probe memo: shares the same lsof / GUI
    /// process probe with the liveness evidence source, reused within the 1s TTL on the same tick.
    private let reachability: CodexReachabilityDetector

    private var consumerTask: Task<Void, Never>?
    private var isStarted = false
    private var isShutdown = false

    private struct TrackedRollout {
        var fileURL: URL
        /// Display name (threads `name ?? title`, continuously refreshed by the manifest stream).
        var meta: CodexRolloutSessionMeta
        /// The turnKey established by the most recent `task_started` / `turn_context`; used for lines that carry no turn_id.
        var currentTurnKey: String?
        /// Most recent activity (max of tail boundary-line renewal and manifest activity time, the over-age eviction baseline).
        var lastActivityAt: Date?
        var tailTask: Task<Void, Never>?
        /// Set of call_ids known to be `request_user_input`; used by `function_call_output` to decide
        /// whether to emit question resolved or tool ended.
        var questionCallIDs: Set<String> = []
    }

    public init(
        threadsIndex: CodexThreadsIndexOwner,
        tailPool: FileTailPool,
        rootURL: URL = AgentMonitorPaths.codexSessionsDirectoryURL(),
        appRunning: any AgentAppRunStateSource,
        cliWindowDetector: CodexCLIWindowDetector = CodexCLIWindowDetector(),
        reachability: CodexReachabilityDetector? = nil,
        clock: @Sendable @escaping () -> Date = { Date() }
    ) {
        self.threadsIndex = threadsIndex
        self.tailPool = tailPool
        self.rootURL = rootURL
        self.admission = SessionFreshnessPolicy()
        self.clock = clock
        self.appRunning = appRunning
        self.cliWindowDetector = cliWindowDetector
        // When not injected (test world), build an independent memo, behaving equivalently to the shared instance in production.
        self.reachability = reachability ?? CodexReachabilityDetector(
            detector: cliWindowDetector,
            appRunning: appRunning,
            sessionRootURL: rootURL,
            clock: clock
        )

        let (stream, continuation) = AsyncStream.makeStream(of: [AgentObservation].self)
        self.batches = stream
        self.batchesContinuation = continuation
    }

    /// Start manifest stream consumption (the downstream consumer has been prepared in advance by Runtime; the upstream source is
    /// activated after this method, and the cold-start batch goes into the buffer without loss). Each activation round resubscribes to the manifest stream
    /// (subscription comes with replay: the full set missed while deactivated is filled in on the spot); on reactivation, tail subscriptions are reattached
    /// for tracked sessions — `deactivate()` stops subscriptions but keeps tracked; resubscription reads from the "replay on discovery" start point,
    /// and the reducer is idempotent per turnKey.
    public func activate() async {
        if isShutdown {
            preconditionFailure("activate() after shutdown(): ingress has terminated and cannot be revived")
        }
        isStarted = true
        guard consumerTask == nil else { return }
        // Collect first, then reattach: startTail writes tracked, and mutating the dictionary during iteration is unsafe.
        let resumable: [(threadID: String, fileURL: URL)] = tracked.compactMap { threadID, entry in
            guard entry.tailTask == nil else { return nil }
            return (threadID, entry.fileURL)
        }
        for item in resumable {
            startTail(threadID: item.threadID, rolloutURL: item.fileURL)
        }
        consumerTask = Task { [weak self, threadsIndex] in
            for await entry in await threadsIndex.makeEntriesStream() {
                guard let self else { return }
                await self.admit(entry, now: self.clock())
            }
        }
    }

    /// Gate deactivated: stop manifest consumption and all tail subscriptions, keeping the `batches` continuation for reuse on
    /// reactivation. The tracked table is kept (the disk is still the source of truth), and on reactivation `activate()` reattaches tail subscriptions.
    public func deactivate() async {
        isStarted = false
        let task = consumerTask
        consumerTask = nil
        task?.cancel()
        await task?.value
        for key in Array(tracked.keys) {
            tracked[key]?.tailTask?.cancel()
            tracked[key]?.tailTask = nil
        }
    }

    /// Process exit path: stop consumption and end the batches stream, for the coordinator to reclaim the consumer.
    public func shutdown() async {
        guard !isShutdown else { return }
        isShutdown = true
        await deactivate()
        batchesContinuation.finish()
    }

    // MARK: - Discovery (manifest stream consumption)

    /// internal (not private): driven directly by tests.
    func admit(_ entry: SessionManifestEntry, now: Date) async {
        let threadID = entry.sessionID.productSessionID

        // Already tracked: archive removal + path switch (resume / compaction rename) + title refresh +
        // activity renewal (the manifest recency and the boundary renewal value take the max — even if the manifest value arrives first
        // after the gate recovers it can renew, so eviction does not depend on the timing "first tick's tail before first tick's evict"). Placed before the reachability
        // gate: the gate only blocks creating cards for new discoveries, and live-value updates of tracked sessions are not blocked, otherwise a rename that did not
        // arrive before the tools were turned off would be lost permanently (`PersistedSessionOwner` contract).
        if var existing = tracked[threadID] {
            if entry.isArchived {
                evictSession(threadID: threadID, now: now)
                return
            }
            var needsRetarget = false
            if let newURL = entry.recordPath,
               newURL.standardizedFileURL.path != existing.fileURL.standardizedFileURL.path {
                existing.fileURL = newURL
                existing.meta.transcriptPath = newURL.path
                existing.currentTurnKey = nil
                needsRetarget = true
            }
            if let title = entry.title, title != existing.meta.title {
                existing.meta.title = title
                SlashVibeLog.log(
                    "title.refresh session=codex/\(String(threadID.prefix(12))) title=\(title.prefix(30))",
                    category: .agent,
                    level: .debug
                )
                batchesContinuation.yield([
                    AgentObservation(
                        sessionID: entry.sessionID,
                        occurredAt: now, observedAt: now,
                        evidence: .persistedRecord,
                        payload: .session(.descriptor(SessionDescriptorObservation(title: title))))
                ])
            }
            if let activity = entry.lastActivityAt,
               activity > (existing.lastActivityAt ?? .distantPast) {
                existing.lastActivityAt = activity
            }
            if needsRetarget {
                existing.tailTask?.cancel()
                existing.tailTask = nil
            }
            tracked[threadID] = existing
            if needsRetarget {
                startTail(threadID: threadID, rolloutURL: existing.fileURL)
            }
            return
        }

        // Admission gate (D4): scan domain empty → no discovery, no eviction. Card cleanup while tools are off is left to
        // LivenessReducer miss, and the disk side reconciles the next time it is reachable.
        let reachability = await currentReachability()
        guard reachability.guiRunning || !reachability.windows.isEmpty else { return }

        // Archived = removal signal (the sole tombstone semantics); an untracked archived row has no card to remove.
        if entry.isArchived { return }

        // New discovery: the 24h window criterion = the manifest `lastActivityAt` (threads.recency — the real turn
        // start time, which loading touches do not advance; for semantics and provenance see the `CodexThreadsIndexOwner`
        // readRows comment). No activity value = skipped, waiting for redelivery; a row with no rollout path (abnormal
        // data) creates no card.
        guard admission.windowEligible(entry.lastActivityAt, missing: .skip, now: now),
              let activity = entry.lastActivityAt,
              let recordPath = entry.recordPath else { return }

        // CLI-mode scan-domain gate (providers.md pitfall D4): when the GUI is not open only files held by windows are tracked —
        // the most recent non-held files create no cards, otherwise they would flash at startup. When the GUI is running all unarchived sessions are reachable.
        let standardizedPath = recordPath.standardizedFileURL.path
        let operability: AgentPresenceClaim.Operability
        let surface: SessionSurface
        if let window = reachability.windows.first(where: { $0.rolloutURL.standardizedFileURL.path == standardizedPath }) {
            let anchor = CodexCLIWindowDetector.reconstructJumpAnchor(
                host: cliWindowDetector.resolveHost(for: window.pid), tty: window.tty)
            operability = anchor.map(AgentPresenceClaim.Operability.anchorable) ?? .heldWithoutAnchor
            surface = .cli
        } else if reachability.guiRunning {
            operability = .anchorable(.application(.codexThread(id: threadID)))
            surface = .gui
        } else {
            // Window-holding filter in CLI mode: do not create the session (not shown, not tailed).
            return
        }

        let facts = await threadsIndex.threadFacts(forThreadID: threadID)
        let meta = CodexRolloutSessionMeta(
            threadID: threadID,
            cwd: facts?.cwd,
            transcriptPath: recordPath.path,
            startedAt: facts?.createdAt,
            parentThreadID: nil,
            title: entry.title)
        tracked[threadID] = TrackedRollout(
            fileURL: recordPath,
            meta: meta,
            currentTurnKey: nil,
            lastActivityAt: activity,
            tailTask: nil
        )
        // Discovery ⇒ operable: the claim pair delivers started + descriptor + jumpAnchor,
        // with occurredAt from threads.created_at (falling back to now when missing).
        let claim = AgentPresenceClaim(
            sessionID: entry.sessionID,
            operability: operability,
            descriptor: SessionDescriptorObservation(
                title: meta.title, workingDirectory: meta.cwd),
            surface: surface,
            occurredAt: facts?.createdAt ?? now)
        batchesContinuation.yield(claim.persistedObservations(observedAt: now))
        startTail(threadID: threadID, rolloutURL: recordPath)
    }

    /// CLI windows and GUI run state (via the shared probe memo — a manifest TTL tick of hundreds of entries cannot
    /// probe entry by entry; shares the same probe result on the same tick as the liveness evidence source).
    private func currentReachability() async -> (windows: [CodexCLIWindowDetector.CLIWindow], guiRunning: Bool) {
        let snapshot = await reachability.snapshot()
        return (snapshot.windows, snapshot.guiHost != nil)
    }

    // MARK: - Eviction

    /// Stop reading over-age sessions (engine 10s wake): a tracked session whose most recent activity (the max of boundary renewal and manifest activity time)
    /// exceeds the 24h window (`SessionFreshnessPolicy.windowStale`, same source as the discovery window) → stop tail and
    /// remove from tracking. This is ingress's own resource decision and sends no event to the reduction layer: hiding sessions that left the window is handled by the
    /// display formula's freshness term (design/perception.md A2.1 "the ingress-side discovery window and stopping tail are resource decisions").
    /// The reachability state is fetched fresh on every eviction tick (D4: no eviction when all tools are off — a persisted record alone cannot prove a session is alive).
    /// internal direct drive is covered by tests (@testable); the engine registration in Composition goes through this method.
    public func evictStaleSessions(now: Date) async {
        // The eviction tick is registered globally by the engine and does not start/stop with the plane: it must spin idle here while the gate is deactivated,
        // otherwise reachability probes (lsof / GUI process introspection) would keep running after the provider is turned off. The guard
        // is the same shape as the manifest source reconcile.
        guard isStarted, !isShutdown else { return }
        let reachability = await currentReachability()
        guard reachability.guiRunning || !reachability.windows.isEmpty else { return }
        for (threadID, entry) in tracked {
            guard let activity = entry.lastActivityAt,
                  admission.windowStale(activity, now: now) else { continue }
            stopTracking(threadID: threadID)
        }
    }

    /// Tail stream termination = rollout file vanished (archive move / cleanup / compaction rename).
    /// When the manifest stream later delivers a new `recordPath` it is rediscovered.
    private func handleTailEnded(threadID: String) {
        guard tracked[threadID] != nil else { return }
        endTrackedSession(threadID: threadID, now: clock())
    }

    /// Archive-bit eviction (manifest isArchived, the sole tombstone): end the tracked session.
    private func evictSession(threadID: String, now: Date) {
        endTrackedSession(threadID: threadID, now: now)
    }

    /// Test observation surface: whether the session is currently in the live tracked set (tracked).
    func isTracked(threadID: String) -> Bool {
        tracked[threadID] != nil
    }

    private func stopTracking(threadID: String) {
        guard var entry = tracked[threadID] else { return }
        entry.tailTask?.cancel()
        entry.tailTask = nil
        tracked[threadID] = nil
    }

    /// Source-side end (archive / file vanished): stop reading and send ended to the reduction layer.
    private func endTrackedSession(threadID: String, now: Date) {
        guard tracked[threadID] != nil else { return }
        stopTracking(threadID: threadID)
        batchesContinuation.yield([
            AgentObservation(
                sessionID: SessionID(product: .codex, productSessionID: threadID),
                occurredAt: now, observedAt: now,
                evidence: .persistedRecord, payload: .session(.ended))
        ])
    }

    // MARK: - Tail subscription (line-increment consumption)

    /// Tail start point of a new subscription: reverse-locate the last turn start line (covering the current turn's turnKey /
    /// progress / abort, avoiding a full replay at startup of an over-long session); on location failure fall back to 0.
    private func replayStartOffset(in url: URL) -> UInt64 {
        UInt64(clamping: (try? RolloutFileLocator.lastMatchingLineStart(
            in: url,
            matching: { line in
                line.contains("\"type\":\"task_started\"")
                    || line.contains("\"type\":\"turn_started\"")
            }
        )) ?? 0)
    }

    private func startTail(threadID: String, rolloutURL: URL) {
        let startOffset = replayStartOffset(in: rolloutURL)
        let increments = tailPool.increments(for: rolloutURL, startingAt: startOffset)
        let task = Task { [weak self] in
            for await increment in increments {
                guard let self else { return }
                await self.consume(
                    lines: increment.lines,
                    threadID: threadID,
                    now: self.clock())
            }
            // A consumer-initiated stop (deactivation / eviction / shutdown / path switch) does not count as file vanished.
            guard !Task.isCancelled else { return }
            await self?.handleTailEnded(threadID: threadID)
        }
        tracked[threadID]?.tailTask = task
    }

    /// Line increments → parser → observation batch (one batch per session; the reducer is idempotent). Activity
    /// renewal recognizes only turn boundary lines and takes the **in-line timestamp** — discovery replay replays historical boundary lines
    /// into tail, and renewing with the tick clock would reset an old session's activity time to the discovery time; the in-line timestamp
    /// is the real activity time. Load markers (thread_settings_applied / turn_context) are likewise
    /// file writes but not activity: a GUI reopen that auto-restores the last thread appends session
    /// context lines to the old rollout, and per-line renewal would let dead cards live forever via load touches.
    private func consume(lines: [String], threadID: String, now: Date) {
        guard var updated = tracked[threadID], !lines.isEmpty else { return }
        var batch: [AgentObservation] = []
        for line in lines {
            if Self.isTurnBoundaryLine(line) {
                let lineTime = Self.lineTimestamp(in: line) ?? now
                if lineTime > (updated.lastActivityAt ?? .distantPast) {
                    updated.lastActivityAt = lineTime
                }
            }
            let output = CodexRolloutParser.parse(
                line: line, session: updated.meta,
                observedAt: now, currentTurnKey: updated.currentTurnKey,
                questionCallIDs: updated.questionCallIDs)
            batch.append(contentsOf: output.observations)
            if let turnKey = output.turnKeyUpdate {
                updated.currentTurnKey = turnKey
            }
            if let questionCallID = output.registeredQuestionCallID {
                updated.questionCallIDs.insert(questionCallID)
            }
        }
        tracked[threadID] = updated
        if !batch.isEmpty {
            batchesContinuation.yield(batch)
        }
    }

    /// Turn boundary lines (the activity renewal boundary set): task_started / turn_started /
    /// task_complete / turn_aborted. Session context lines (thread_settings_applied /
    /// turn_context) are not in this set.
    static func isTurnBoundaryLine(_ line: String) -> Bool {
        line.contains("\"type\":\"task_started\"")
            || line.contains("\"type\":\"turn_started\"")
            || line.contains("\"type\":\"task_complete\"")
            || line.contains("\"type\":\"turn_aborted\"")
    }

    /// The in-line `timestamp` of a boundary line (a field at the start of the line, reading only a small head segment). The formatter is created on the spot:
    /// the static storage of ISO8601DateFormatter would trigger concurrency-safety checks, while boundary lines are low-frequency.
    private static func lineTimestamp(in line: String) -> Date? {
        let head = line.prefix(128)
        guard let start = head.range(of: "\"timestamp\":\""),
              let end = head.range(of: "\"", range: start.upperBound..<head.endIndex)
        else { return nil }
        let iso = head[start.upperBound..<end.lowerBound]
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: String(iso)) ?? ISO8601DateFormatter().date(from: String(iso))
    }
}

// MARK: - RolloutSessionLocationSource

extension CodexRolloutIngress {
    /// Currently tracked session → rollout file path (liveness activity judgment scope).
    /// threadID is the productSessionID; tracked is keyed by threadID.
    public func mappedRolloutFiles() async -> [SessionID: URL] {
        var result: [SessionID: URL] = [:]
        for (threadID, entry) in tracked {
            result[SessionID(product: .codex, productSessionID: threadID)] = entry.fileURL
        }
        return result
    }
}
