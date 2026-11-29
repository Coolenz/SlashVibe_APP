import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Claude transcript ingress — persisted integration (Claude on-disk source of truth).
///
/// This class is a **consumer** of the manifest stream + line-increment stream, with no polling loop or directory enumeration of its own:
/// - **Discovery** = subscribing to the manifest stream — the registry source (CLI runtime, entries already passed the holding judgment) and
///   the GUI store source (GUI list, driven by FSEvents + TTL; one source per subscription-form root).
/// - **Line reading** = subscribing to the tail pool (`FileTailSource`, woken every 3s by the unified tick engine),
///   one subscription per session, with the start offset = reverse-locating the start of the last main turn (replayed unconditionally
///   on discovery, same reading as Codex).
/// - **Eviction** = over-age goes through `evictStaleSessions` (woken every 10s by the engine, based on the continuously refreshed
///   most recent activity time of the manifest stream, judged the same for tracked / GUI-only); file disappearance (including
///   compaction rename) goes through the tail stream termination callback; GUI-only sessions are evicted by the archive bit, and hard deletion
///   is wrapped up by liveness miss.
///
/// Business semantics:
/// - **Admission gate** (providers.md pitfall D4): when all tools are off, nothing is discovered or evicted — a persisted record
///   alone cannot prove a session is alive. Below the gate there is still a session-level discovery predicate ("discovered ⇒ operable"):
///   registry holding (source verified) ∨ desktop app running ∧ unarchived member of the GUI list.
/// - **Anchor**: goes uniformly through `anchorResolver` (which contains the same-order
///   fallback of CLI terminal derivation → GUI deep link); an already tracked session with no anchor gets one application anchor re-emitted after the GUI opens
///   (the TTL redelivery of the GUI manifest stream triggers re-evaluation — the anchor can be re-emitted even if the GUI opens later).
/// - Transcript discovery still reads meta once (title reverse scan / cwd / first-line timestamp) — the read-layer port
///   contract leaves "start offset and discovery-time meta reading" to the consumer (see the `FileTailSource` documentation).
///
/// Tail observation has no gate — the gate applies only to discovery and eviction, and line increments of already tracked sessions keep reducing. Registry unavailable ⇒ the CLI branch narrows silently (no entries, no discovery), and the GUI branch
/// is an independent evidence surface and is not blocked.
public actor ClaudeTranscriptIngress: PersistedSessionOwner {

    public let batches: AsyncStream<[AgentObservation]>
    private let batchesContinuation: AsyncStream<[AgentObservation]>.Continuation

    /// The GUI store source is one per subscription-form root (official `Claude` / custom-3p `Claude-3p` /
    /// dev variants, see `AgentMonitorPaths.claudeGuiSessionStoreDirectoryURLs`);
    /// the manifest streams are subscribed per source, and session-level reverse lookup takes the first hit in order.
    private let guiManifests: [ClaudeGUISessionStoreOwner]
    private let registryManifest: ClaudeSessionRegistryOwner
    private let tailPool: FileTailPool
    private let clock: @Sendable () -> Date
    private let isToolReachable: @Sendable () -> Bool
    /// Desktop app running signal (GUI mode switch): the discovery gate for GUI manifest entries.
    private let isGuiRunning: @Sendable () -> Bool
    /// Jump anchor derivation: registry → pid → tty/host → JumpAnchor, including the GUI deep link
    /// fallback; if none can be derived → nil (an honest none).
    private let anchorResolver: @Sendable (SessionID) async -> JumpAnchor?

    private var tracked: [String: TrackedTranscript] = [:]
    /// GUI-only sessions (manifest entry `recordPath == nil` — there is a GUI session file but no derivable
    /// transcript): cliSessionID → tracked state. Admission and transcript discovery share the same
    /// 24h activity window (the window gate is before the observation-mode fork); once a CLI transcript appears it is upgraded to
    /// tracked (the CLI is the primary source).
    private var trackedGuiOnly: [String: TrackedGUIOnlySession] = [:]
    private var consumerTasks: [Task<Void, Never>] = []
    private var isStarted = false
    private var isShutdown = false

    /// Source of a manifest entry (the discovery predicate branches by source: registry = verified holding, GUI store = list membership).
    /// Infrastructure-internal assembly semantics, not entering the Domain entry (the shallowest common layer).
    enum ManifestOrigin {
        case registry
        case gui
    }

    private struct TrackedTranscript {
        let fileURL: URL
        var title: String?
        var cwd: String?
        var currentTurnKey: String?
        var hasEmittedJumpAnchor: Bool
        /// Most recent activity (the sole refresh source = max-merge of manifest activity values; tail line increments take no part in
        /// renewal — the time criterion is unified to real activity across the whole chain).
        var lastActivityAt: Date?
        var tailTask: Task<Void, Never>?
    }

    private struct TrackedGUIOnlySession {
        var fileURL: URL
        var title: String?
        /// Most recent activity (the over-age eviction baseline, sourced from the manifest activity value as with transcript discovery;
        /// falls back to the discovery time when missing).
        var lastActivityAt: Date?
    }

    /// 24h window criterion (single source of numeric semantics). On the Claude side a missing activity value = let through, with semantics by source: registry
    /// source = process holding is a stronger presence signal than time; GUI store source = a just-created zero-turn session store has not written an
    /// activity value, there is no better criterion, so it is let through by list membership.
    private let admission = SessionFreshnessPolicy()

    public init(
        guiManifests: [ClaudeGUISessionStoreOwner],
        registryManifest: ClaudeSessionRegistryOwner,
        tailPool: FileTailPool,
        isToolReachable: @escaping @Sendable () -> Bool,
        isGuiRunning: @escaping @Sendable () -> Bool,
        anchorResolver: @escaping @Sendable (SessionID) async -> JumpAnchor? = { _ in nil },
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.guiManifests = guiManifests
        self.registryManifest = registryManifest
        self.tailPool = tailPool
        self.isToolReachable = isToolReachable
        self.isGuiRunning = isGuiRunning
        self.anchorResolver = anchorResolver
        self.clock = clock

        let (stream, continuation) = AsyncStream.makeStream(of: [AgentObservation].self)
        self.batches = stream
        self.batchesContinuation = continuation
    }

    /// Start manifest stream consumption (the downstream consumer has been prepared in advance by Runtime; the upstream source is
    /// activated after this method, and the cold-start batch goes into the buffer without loss). Each activation round resubscribes to the two manifest streams
    /// (subscription comes with replay: the full set missed while deactivated is filled in on the spot); on reactivation, tail subscriptions are reattached
    /// for tracked sessions — `deactivate()` stops subscriptions but keeps tracked, and TTL redelivery only refreshes the activity time and
    /// does not rebuild subscriptions; resubscription reads from the "replay on discovery" start point, and the reducer is idempotent per turnKey.
    public func activate() async {
        if isShutdown {
            preconditionFailure("activate() after shutdown(): ingress has terminated and cannot be revived")
        }
        isStarted = true
        guard consumerTasks.isEmpty else { return }
        // Collect first, then reattach: startTail writes tracked, and mutating the dictionary during iteration is unsafe.
        let resumable: [(sessionKey: String, fileURL: URL)] = tracked.compactMap { key, entry in
            guard entry.tailTask == nil else { return nil }
            return (sessionKey: key, fileURL: entry.fileURL)
        }
        for item in resumable {
            startTail(sessionKey: item.sessionKey, transcriptURL: item.fileURL)
        }
        let guiTasks = guiManifests.map { guiManifest in
            Task { [weak self, guiManifest] in
                for await entry in await guiManifest.makeEntriesStream() {
                    guard let self else { return }
                    await self.admit(entry, origin: .gui, now: self.clock())
                }
            }
        }
        let registryTask = Task { [weak self, registryManifest] in
            for await entry in await registryManifest.makeEntriesStream() {
                guard let self else { return }
                await self.admit(entry, origin: .registry, now: self.clock())
            }
        }
        consumerTasks = guiTasks + [registryTask]
    }

    /// Gate deactivated: stop manifest consumption and all tail subscriptions, keeping the `batches` continuation for reuse on
    /// reactivation. The tracked table is kept (the disk is still the source of truth), and on reactivation `activate()` reattaches tail
    /// subscriptions and the manifest stream's TTL reconciliation refreshes activity times.
    public func deactivate() async {
        isStarted = false
        let tasks = consumerTasks
        consumerTasks = []
        for task in tasks {
            task.cancel()
        }
        for task in tasks {
            await task.value
        }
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

    /// Multi-store-root session-level reverse lookup: a session record exists only in the store corresponding to the subscription form that created it
    /// (the same cliSessionID is not duplicated across stores), and the first hit in candidate-root order is the owning store.
    private func guiSessionEntry(forCliSessionID cliSessionID: String) async -> ClaudeCodeGUISessionEntry? {
        for guiManifest in guiManifests {
            if let entry = await guiManifest.guiSessionEntry(forCliSessionID: cliSessionID) {
                return entry
            }
        }
        return nil
    }

    /// internal (not private): driven directly by tests.
    func admit(_ entry: SessionManifestEntry, origin: ManifestOrigin, now: Date) async {
        let sessionKey = entry.sessionID.productSessionID

        // Already tracked by transcript: title refresh + GUI anchor completion and most-recent-activity refresh (idempotent,
        // TTL redelivery is exactly the carrier for re-evaluating the gate). Placed before the reachability gate: the gate only blocks creating cards for new discoveries,
        // and live-value updates of tracked sessions are not blocked, otherwise a rename that did not arrive before the tools were turned off would be lost permanently
        // (`PersistedSessionOwner` contract).
        if var existing = tracked[sessionKey] {
            if let title = entry.title, title != existing.title {
                existing.title = title
                emitTitleUpdate(sessionID: entry.sessionID, title: title, now: now)
            }
            if origin == .gui, !entry.isArchived, isGuiRunning(), !existing.hasEmittedJumpAnchor {
                let sessionID = SessionID(product: .claudeCode, productSessionID: sessionKey)
                batchesContinuation.yield([
                    AgentPresenceClaim.persistedJumpAnchorObservation(
                        sessionID: sessionID,
                        anchor: .application(.claudeDesktopSession(sessionID: sessionKey)),
                        observedAt: now
                    )
                ])
                existing.hasEmittedJumpAnchor = true
            }
            if let activity = entry.lastActivityAt {
                existing.lastActivityAt = max(existing.lastActivityAt ?? .distantPast, activity)
            }
            tracked[sessionKey] = existing
            return
        }

        // Admission gate (D4): scan domain empty → no discovery, no eviction. Card cleanup while tools are off is left to
        // LivenessReducer miss, and the disk side reconciles the next time it is reachable.
        guard isToolReachable() else { return }

        switch origin {
        case .registry:
            // CLI discovery: the registry source has already passed the holding judgment; when an entry has no activity time it is let through — holding
            // itself is a strong presence signal.
            guard let recordPath = entry.recordPath else { return }
            // The registry `updatedAt` includes launch writes (opening an old session in the GUI launches the host process),
            // which is not turn evidence — before admission, validate against the timestamp of the transcript's last real turn line
            // (`SessionManifestEntry.lastActivityAt` semantic contract; the tracking baseline still takes the manifest value).
            let activity = Self.lastTurnActivity(in: recordPath) ?? entry.lastActivityAt
            guard admission.windowEligible(activity, missing: .admit, now: now) else { return }
            await discoverTranscript(
                sessionKey: sessionKey,
                transcriptURL: recordPath,
                origin: origin,
                lastActivityAt: entry.lastActivityAt,
                now: now)

        case .gui:
            // Archived = the removal signal of GUI-only sessions (the sole tombstone semantics); tracked transcript
            // sessions are not evicted by archive (retirement goes through liveness miss).
            if entry.isArchived {
                if trackedGuiOnly[sessionKey] != nil {
                    batchesContinuation.yield([endedObservation(sessionKey: sessionKey, now: now)])
                    trackedGuiOnly[sessionKey] = nil
                }
                return
            }
            guard isGuiRunning() else { return }
            // The 24h window gate sits before the observation-mode fork: GUI list membership is the discovery predicate and does not exempt
            // narrowing of the activity window (design/mechanisms.md §Parameters "Scan window") — transcript and GUI-only
            // are two observation carriers under the same admission semantics.
            guard admission.windowEligible(entry.lastActivityAt, missing: .admit, now: now) else { return }
            if let recordPath = entry.recordPath {
                await discoverTranscript(
                    sessionKey: sessionKey,
                    transcriptURL: recordPath,
                    origin: origin,
                    lastActivityAt: entry.lastActivityAt,
                    now: now)
            } else if trackedGuiOnly[sessionKey] == nil {
                await discoverGuiOnly(sessionKey: sessionKey, manifestEntry: entry, now: now)
            } else if var guiOnly = trackedGuiOnly[sessionKey],
                      let guiEntry = await guiSessionEntry(forCliSessionID: sessionKey) {
                // Already tracked GUI-only session: the account/org directory may change, so refresh the file path;
                // title changes land as descriptor observations under the same rule as transcript sessions.
                guiOnly.fileURL = guiEntry.fileURL
                if let activity = guiEntry.lastActivityAt {
                    guiOnly.lastActivityAt = max(guiOnly.lastActivityAt ?? .distantPast, activity)
                }
                if let title = guiEntry.title, title != guiOnly.title {
                    guiOnly.title = title
                    emitTitleUpdate(sessionID: entry.sessionID, title: title, now: now)
                }
                trackedGuiOnly[sessionKey] = guiOnly
            }
        }
    }

    /// Live title value update (`PersistedSessionOwner` contract): a title change redelivered by the manifest
    /// lands as a descriptor observation, merged by the reducer into the already built session via last-writer-wins.
    private func emitTitleUpdate(sessionID: SessionID, title: String, now: Date) {
        SlashVibeLog.log(
            "title.refresh session=claudeCode/\(String(sessionID.productSessionID.prefix(12))) "
                + "title=\(title.prefix(30))",
            category: .agent,
            level: .debug
        )
        batchesContinuation.yield([
            AgentObservation(
                sessionID: sessionID,
                occurredAt: now, observedAt: now,
                evidence: .persistedRecord,
                payload: .session(.descriptor(SessionDescriptorObservation(title: title))))
        ])
    }

    /// Transcript discovery: single meta read + anchor pairing + presence claim + tail subscription.
    /// `lastActivityAt` takes the manifest entry's activity time (registry updatedAt / GUI
    /// lastActivityAt, same source as the file mtime) — the baseline for over-age eviction; falls back to the discovery time when missing.
    private func discoverTranscript(
        sessionKey: String,
        transcriptURL: URL,
        origin: ManifestOrigin,
        lastActivityAt: Date?,
        now: Date
    ) async {
        let meta = Self.scanMeta(of: transcriptURL)
        let sessionID = SessionID(product: .claudeCode, productSessionID: sessionKey)
        // Anchor: the derivation resolver takes priority (including the same-order fallback of CLI terminal → GUI deep link); GUI list
        // membership means the deep-link target exists, and when derivation yields nothing the ingress side falls back to direct assignment — equivalent in order to the old
        // `(cliHeld ? resolver : nil) ?? (guiListed ? appAnchor : nil)`.
        let anchor = (await anchorResolver(sessionID))
            ?? ((origin == .gui && isGuiRunning())
                ? JumpAnchor.application(.claudeDesktopSession(sessionID: sessionKey))
                : nil)
        tracked[sessionKey] = TrackedTranscript(
            fileURL: transcriptURL,
            title: meta.title,
            cwd: meta.cwd,
            currentTurnKey: nil,
            hasEmittedJumpAnchor: anchor != nil,
            lastActivityAt: lastActivityAt ?? now,
            tailTask: nil
        )
        // CLI transcript appears → remove from GUI-only tracking (the CLI is the primary source).
        trackedGuiOnly[sessionKey] = nil

        let claim = AgentPresenceClaim(
            sessionID: sessionID,
            operability: anchor.map(AgentPresenceClaim.Operability.anchorable) ?? .heldWithoutAnchor,
            descriptor: (meta.title != nil || meta.cwd != nil)
                ? SessionDescriptorObservation(title: meta.title, workingDirectory: meta.cwd)
                : nil,
            occurredAt: meta.startedAt ?? now)
        batchesContinuation.yield(claim.persistedObservations(observedAt: now))
        startTail(sessionKey: sessionKey, transcriptURL: transcriptURL)
    }

    /// GUI-only session discovery (there is a GUI session file but no derivable transcript — the admission window has already
    /// passed the gate before the fork): deep-link anchor + presence claim, no tail attached. The discovery gate is
    /// isGuiRunning — GUI list files remain on disk after the app exits and cannot alone serve as
    /// presence evidence.
    private func discoverGuiOnly(
        sessionKey: String,
        manifestEntry: SessionManifestEntry,
        now: Date
    ) async {
        guard let guiEntry = await guiSessionEntry(forCliSessionID: sessionKey) else { return }
        trackedGuiOnly[sessionKey] = TrackedGUIOnlySession(
            fileURL: guiEntry.fileURL,
            title: guiEntry.title,
            lastActivityAt: guiEntry.lastActivityAt ?? now
        )
        let sessionID = SessionID(product: .claudeCode, productSessionID: sessionKey)
        let claim = AgentPresenceClaim(
            sessionID: sessionID,
            operability: .anchorable(.application(.claudeDesktopSession(sessionID: sessionKey))),
            descriptor: (guiEntry.title != nil || guiEntry.cwd != nil)
                ? SessionDescriptorObservation(title: guiEntry.title, workingDirectory: guiEntry.cwd)
                : nil,
            occurredAt: guiEntry.createdAt ?? now)
        batchesContinuation.yield(claim.persistedObservations(observedAt: now))
    }

    // MARK: - Eviction

    /// Stop reading over-age sessions (engine 10s wake): tracked / GUI-only sessions whose most recent activity is beyond the 24h window
    /// (`SessionFreshnessPolicy.windowStale`, same source as the discovery window) → stop tail, remove from tracking.
    /// This is ingress's own resource decision and sends no event to the reduction layer: hiding sessions that left the window is handled by the display formula's
    /// freshness term (design/perception.md A2.1 "the ingress-side discovery window and stopping tail are resource decisions"). An unknown activity value
    /// does not evict, waiting for the manifest to redeliver the value.
    /// internal direct drive is covered by tests (@testable); the engine registration in Composition goes through this method.
    public func evictStaleSessions(now: Date) {
        // The eviction tick is registered globally by the engine and does not start/stop with the plane: it must spin idle here while the gate is deactivated,
        // otherwise reachability probes (pgrep, etc.) would keep running after the provider is turned off. The guard is the same shape as the manifest source
        // reconcile.
        guard isStarted, !isShutdown else { return }
        guard isToolReachable() else { return }
        for (sessionKey, entry) in tracked {
            guard let activity = entry.lastActivityAt,
                  admission.windowStale(activity, now: now) else { continue }
            stopTracking(sessionKey: sessionKey)
        }
        for (sessionKey, session) in trackedGuiOnly {
            guard let activity = session.lastActivityAt,
                  admission.windowStale(activity, now: now) else { continue }
            trackedGuiOnly[sessionKey] = nil
        }
    }

    /// Tail stream termination = transcript vanished (cleanup / move / compaction rename) — corresponds to the old
    /// rescan's fileExists eviction. When the manifest stream later delivers a new recordPath it is rediscovered.
    private func handleTailEnded(sessionKey: String) {
        guard tracked[sessionKey] != nil else { return }
        endTrackedSession(sessionKey: sessionKey, now: clock())
    }

    private func stopTracking(sessionKey: String) {
        guard var entry = tracked[sessionKey] else { return }
        entry.tailTask?.cancel()
        entry.tailTask = nil
        tracked[sessionKey] = nil
    }

    /// Test observation surface: whether the session is currently in the live tracked set / GUI-only tracked set.
    func isTracked(sessionKey: String) -> Bool {
        tracked[sessionKey] != nil
    }

    func isTrackingGuiOnly(sessionKey: String) -> Bool {
        trackedGuiOnly[sessionKey] != nil
    }

    /// Source-side end (file vanished): stop reading and send ended to the reduction layer.
    private func endTrackedSession(sessionKey: String, now: Date) {
        guard tracked[sessionKey] != nil else { return }
        stopTracking(sessionKey: sessionKey)
        batchesContinuation.yield([endedObservation(sessionKey: sessionKey, now: now)])
    }

    private func endedObservation(sessionKey: String, now: Date) -> AgentObservation {
        AgentObservation(
            sessionID: SessionID(product: .claudeCode, productSessionID: sessionKey),
            occurredAt: now, observedAt: now,
            evidence: .persistedRecord, payload: .session(.ended))
    }

    // MARK: - Tail subscription (line-increment consumption)

    private func startTail(sessionKey: String, transcriptURL: URL) {
        let startOffset = Self.replayStartOffset(in: transcriptURL)
        let increments = tailPool.increments(for: transcriptURL, startingAt: startOffset)
        let task = Task { [weak self] in
            for await increment in increments {
                guard let self else { return }
                await self.consume(
                    lines: increment.lines,
                    sessionKey: sessionKey,
                    now: self.clock()
                )
            }
            // A consumer-initiated stop (stop / eviction / shutdown) does not count as file vanished.
            guard !Task.isCancelled else { return }
            await self?.handleTailEnded(sessionKey: sessionKey)
        }
        tracked[sessionKey]?.tailTask = task
    }

    /// Line increments → parser → observation batch (one batch per session; the reducer is idempotent, and batch boundaries across sessions
    /// carry no semantics).
    private func consume(lines: [String], sessionKey: String, now: Date) {
        guard var updated = tracked[sessionKey] else { return }
        let sessionID = SessionID(product: .claudeCode, productSessionID: sessionKey)
        var batch: [AgentObservation] = []
        for line in lines {
            let output = ClaudeTranscriptParser.parse(
                line: line,
                sessionID: sessionID,
                observedAt: now,
                currentTurnKey: updated.currentTurnKey
            )
            batch.append(contentsOf: output.observations)
            if let turnKey = output.turnKeyUpdate {
                updated.currentTurnKey = turnKey
            }
            if let title = output.titleUpdate, title != updated.title {
                updated.title = title
                batch.append(descriptorUpdate(sessionID, title: title, cwd: nil, now))
            }
            if let cwd = output.cwdUpdate, cwd != updated.cwd {
                updated.cwd = cwd
                batch.append(descriptorUpdate(sessionID, title: nil, cwd: cwd, now))
            }
        }
        tracked[sessionKey] = updated
        if !batch.isEmpty {
            batchesContinuation.yield(batch)
        }
    }

    private func descriptorUpdate(
        _ sessionID: SessionID, title: String?, cwd: String?, _ now: Date
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID, occurredAt: now, observedAt: now,
            evidence: .persistedRecord,
            payload: .session(.descriptor(SessionDescriptorObservation(
                title: title, workingDirectory: cwd))))
    }

    // MARK: - Meta head scan (single read at discovery)

    /// Extract cwd / startedAt (file head ≤64KB) and the title.
    ///
    /// The title does not use the head scan: ai-title / custom-title are written asynchronously by Claude and often land in the
    /// middle or back of the file (the 64KB head scan misses them; 543166c2 verified an update only at 70KB). Use `RolloutFileLocator`
    /// to reverse-locate the **last** title line — the same generic primitive, replicating the discovery-time reading of Codex title completion.
    static func scanMeta(of url: URL) -> (title: String?, cwd: String?, startedAt: Date?) {
        let title = lastTitleLine(in: url).flatMap(Self.title(from:))
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (title, nil, nil) }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 65_536), !data.isEmpty else { return (title, nil, nil) }

        var cwd: String?
        var startedAt: Date?
        for chunk in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(chunk)) as? [String: Any] else {
                continue
            }
            if cwd == nil, let c = object["cwd"] as? String, !c.isEmpty { cwd = c }
            if startedAt == nil,
               let timestamp = object["timestamp"] as? String {
                // Same reason as the parser: timestamp carries milliseconds, so the `.iso8601` strategy that can parse fractional
                // seconds must be used (ISO8601DateFormatter would return nil).
                startedAt = try? Date(timestamp, strategy: .iso8601)
            }
            if cwd != nil, startedAt != nil { break }
        }
        return (title, cwd, startedAt)
    }

    /// The in-line timestamp of the last real turn line of the transcript (human main turn / assistant message)
    /// — the activity source-of-truth check for registry-sourced entries. Same semantics as Codex recency (last turn boundary line):
    /// loading / launching does not append such lines; the GUI host and the terminal process write the same transcript,
    /// and the real activity of both driving surfaces merges here.
    static func lastTurnActivity(in url: URL) -> Date? {
        guard let offset = try? RolloutFileLocator.lastMatchingLineStart(
            in: url,
            matching: { line in
                (line.contains("\"type\":\"user\"") && line.contains("\"promptId\""))
                    || line.contains("\"type\":\"assistant\"")
            }
        ) else { return nil }
        guard let line = readLine(from: url, at: offset),
              let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let timestamp = object["timestamp"] as? String else { return nil }
        // Same reason as scanMeta: timestamp carries milliseconds, so a strategy that can parse fractional seconds is required.
        return try? Date(timestamp, strategy: .iso8601)
    }

    /// Tail start point of a new subscription: unconditionally reverse-locate the start of the last main turn and replay (same reading as Codex).
    /// The location excludes tool_result / sidechain / interrupt lines — tool_result carries `promptId` just like the main turn,
    /// and landing on it would miss the prompt text of this turn's human line; landing on an interrupt line would leave currentTurnKey
    /// empty with nowhere for abort to land. When no line matches, fall back to 0 (replay the whole file, idempotent per turnKey in the reducer,
    /// at the bounded cost of one extra read).
    static func replayStartOffset(in url: URL) -> UInt64 {
        (try? RolloutFileLocator.lastMatchingLineStart(
            in: url,
            matching: { line in
                line.contains("\"type\":\"user\"")
                    && line.contains("\"promptId\"")
                    && !line.contains("\"tool_result\"")
                    && !line.contains("\"isSidechain\":true")
                    && !line.contains("[Request interrupted by user")
            }
        )) ?? 0
    }

    /// Reverse-locate the last title line (ai-title / custom-title), returning the whole-line JSON.
    private static func lastTitleLine(in url: URL) -> String? {
        guard let offset = try? RolloutFileLocator.lastMatchingLineStart(
            in: url,
            matching: { line in
                line.contains("\"type\":\"ai-title\"") || line.contains("\"type\":\"custom-title\"")
            }
        ) else { return nil }
        return readLine(from: url, at: offset)
    }

    /// Extract the title from a title line. Fields are camelCase (`aiTitle` / `customTitle`);
    /// the reverse scan takes the "last written" line, and a user's manual-rename custom-title is usually later than ai-title.
    private static func title(from line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let t = object["customTitle"] as? String, !t.isEmpty { return t }
        if let t = object["aiTitle"] as? String, !t.isEmpty { return t }
        return nil
    }

    /// Read a whole line from a given byte offset (to the next newline or end of file, capped at 64KB to guard against over-long single lines).
    private static func readLine(from url: URL, at offset: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: offset)) != nil else { return nil }
        var data = Data()
        while data.count <= 65_536,
              let chunk = try? handle.read(upToCount: 8_192), !chunk.isEmpty {
            data.append(chunk)
            if data.firstIndex(of: 0x0A) != nil { break }
        }
        guard let newline = data.firstIndex(of: 0x0A) else {
            return data.isEmpty ? nil : String(data: data, encoding: .utf8)
        }
        return String(data: data[data.startIndex..<newline], encoding: .utf8)
    }
}

// MARK: - RolloutSessionLocationSource

extension ClaudeTranscriptIngress {
    /// Currently tracked session → file path (activity judgment scope).
    /// CLI transcript first; GUI-only sessions are completed with the GUI session file path.
    public func mappedRolloutFiles() async -> [SessionID: URL] {
        var result: [SessionID: URL] = [:]
        for (sessionKey, entry) in tracked {
            result[SessionID(product: .claudeCode, productSessionID: sessionKey)] = entry.fileURL
        }
        for (sessionKey, guiOnly) in trackedGuiOnly {
            result[SessionID(product: .claudeCode, productSessionID: sessionKey)] = guiOnly.fileURL
        }
        return result
    }
}
