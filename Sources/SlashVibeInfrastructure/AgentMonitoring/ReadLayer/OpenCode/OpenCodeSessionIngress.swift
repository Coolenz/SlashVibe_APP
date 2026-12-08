import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// OpenCode persisted integration (`PersistedSessionOwner`): TUI holding records → jump anchor;
/// manifest × holding records → pair on discovery.
///
/// - The jump anchor comes only from holding records and does not read the manifest: when the session database cannot be read (schema drift, no database file) jumping stays available.
/// - Discovery gate = a live TUI exists (including one parked on the home page): a TUI's session list can scroll to sessions
///   of any working directory, the same nature as the Codex GUI list — discover all unarchived sessions
///   in the manifest's display window; with no TUI the manifest creates no cards (same gate as design/agents/opencode.md "Discovery"), and sessions are brought onto the island by
///   live frames. Discovery delivers started + descriptor + jump anchor (`AgentPresenceClaim`).
///   The same gate holds for over-age eviction: nothing stops being tracked while no TUI is open.
///   Turns are not replayed: a turn in progress when SlashVibe restarts waits for the next live frame to fill it in (see design/agents/opencode.md,
///   "Record reading").
///
/// Driving: the manifest stream (`OpenCodeSessionIndexOwner`) updates entries; the engine tick calls `refresh()` to read holding records.
/// The process facts of a round — a live TUI, the service — come from `OpenCodeReachabilityDetector`, the one owner of OpenCode's probes.
public actor OpenCodeSessionIngress: PersistedSessionOwner {
    public nonisolated let batches: AsyncStream<[AgentObservation]>
    private let continuation: AsyncStream<[AgentObservation]>.Continuation

    private let index: OpenCodeSessionIndexOwner
    private let reachability: OpenCodeReachabilityDetector
    private let admission = SessionFreshnessPolicy()
    private var entries: [String: SessionManifestEntry] = [:]
    /// Sessions discovered through manifest pairing; liveness evidence covers only these sessions.
    private var tracked: Set<String> = []
    private var consumer: Task<Void, Never>?
    private var isStarted = false
    private var isStopped = false

    public init(index: OpenCodeSessionIndexOwner, reachability: OpenCodeReachabilityDetector) {
        self.index = index
        self.reachability = reachability
        let (stream, continuation) = AsyncStream.makeStream(of: [AgentObservation].self)
        self.batches = stream
        self.continuation = continuation
    }

    public func activate() async {
        if isStopped { preconditionFailure("activate() after shutdown(): ingress has terminated and cannot be revived") }
        guard !isStarted else { return }
        isStarted = true
        let stream = await index.makeEntriesStream()
        consumer = Task { [weak self] in
            for await entry in stream {
                await self?.apply(entry)
            }
        }
    }

    public func deactivate() async {
        isStarted = false
        consumer?.cancel()
        consumer = nil
    }

    public func shutdown() async {
        await deactivate()
        isStopped = true
        continuation.finish()
    }

    public func mappedRolloutFiles() async -> [SessionID: URL] {
        var mapped: [SessionID: URL] = [:]
        for id in tracked {
            if let entry = entries[id], let path = entry.recordPath { mapped[entry.sessionID] = path }
        }
        return mapped
    }

    // MARK: - Eviction (`PersistedSessionOwner`)

    /// The gate of discovery and eviction (design/agents/opencode.md "Discovery"): no live TUI exists, including one parked on the home page.
    public func isAgentProgramRunning() async -> Bool {
        await reachability.snapshot().agentProgramRunning
    }

    /// Tracked sessions. Empty while deactivated or terminated: the eviction round is registered globally by the engine and does not
    /// start or stop with the plane, and an empty set is what keeps that round idle and read-free after the provider is turned off.
    public func trackedActivities() async -> [TrackedActivity] {
        guard isStarted, !isStopped else { return [] }
        return tracked.compactMap { id in
            entries[id].map { TrackedActivity(sessionID: $0.sessionID, lastActivityAt: $0.lastActivityAt) }
        }
    }

    /// Over-age stop: drop the session from tracking. Nothing reaches the reduction layer (design/perception.md "Display formula");
    /// the shared eviction round decides which sessions this is called for.
    public func stopTracking(_ sessionID: SessionID) async {
        tracked.remove(sessionID.productSessionID)
    }

    /// Test observation surface: the product session ids currently tracked.
    func trackedSessionIDs() -> Set<String> {
        tracked
    }

    /// Engine tick: discover sessions from the manifest and keep re-issuing jump anchors for sessions that are "tracked ∪ shown by a TUI".
    ///
    /// Manifest discovery only populates sessions inside the session database; sessions rebuilt by live frames are not in the manifest
    /// and can only get an anchor from the fact that "a TUI is showing it", so the two sources are unioned.
    /// The anchor is issued every tick: when a session is swept out of the window, or reopened by a live frame after ending, the content record is rebuilt whole
    /// and the anchor is lost with it, then restored on the next tick; identical anchors are ignored by the reducer as duplicates.
    public func refresh(now: Date = Date()) async {
        guard isStarted, !isStopped else { return }
        let records = (await reachability.snapshot()).viewers.value ?? []
        let agentProgramRunning = !records.isEmpty
        var batch: [AgentObservation] = []
        for (id, entry) in entries {
            // A live TUI, including one parked on the home page, is the agent program (design/agents/opencode.md "Discovery").
            let decision = await SessionAdmission.decide(isTracked: tracked.contains(id)) { agentProgramRunning }
            guard decision == .discover, !entry.isArchived else { continue }
            guard admission.windowEligible(entry.lastActivityAt, missing: .skip, now: now) else { continue }
            tracked.insert(id)
            let directory = await index.directory(forSessionID: id)
            let claim = AgentPresenceClaim(
                sessionID: entry.sessionID,
                operability: Self.anchorHost(records, viewing: id)
                    .map { AgentPresenceClaim.Operability.anchorable(
                        .terminal(.openCodeSession(host: $0, sessionID: id))
                    ) } ?? .heldWithoutAnchor,
                descriptor: entry.title == nil && directory == nil
                    ? nil
                    : SessionDescriptorObservation(title: entry.title, workingDirectory: directory),
                occurredAt: entry.lastActivityAt ?? now
            )
            batch.append(contentsOf: claim.persistedObservations(observedAt: now))
        }
        var anchorTargets = tracked
        for record in records {
            if let id = record.sessionID { anchorTargets.insert(id) }
        }
        for id in anchorTargets {
            guard let host = Self.anchorHost(records, viewing: id) else { continue }
            batch.append(AgentPresenceClaim.persistedJumpAnchorObservation(
                sessionID: SessionID(product: .openCode, productSessionID: id),
                anchor: .terminal(.openCodeSession(host: host, sessionID: id)),
                observedAt: now
            ))
        }
        guard !batch.isEmpty else { return }
        continuation.yield(batch)
    }

    /// Anchor host: the TUI showing that session first, otherwise the TUI that most recently switched sessions — the same rule as
    /// `OpenCodeViewerRegistry.jumpTarget(sessionID:)` (a TUI can switch to any session, and the executor reselects the TUI by sessionID; the host here is only for the island card label). A TUI whose terminal
    /// is unrecognizable does not take part (no unreliable anchor is constructed).
    /// A TUI whose terminal is unrecognizable does not take part (no unreliable anchor is constructed).
    private nonisolated static func anchorHost(
        _ records: [OpenCodeViewerRecord], viewing sessionID: String
    ) -> TerminalHost? {
        let candidates = records
            .compactMap { record in
                TerminalContextAnchor.terminalHost(from: record.termProgram).map { (record, $0) }
            }
            .sorted { $0.0.updatedAt > $1.0.updatedAt }
        return (candidates.first { $0.0.sessionID == sessionID } ?? candidates.first)?.1
    }

    /// Archived = source-side end: already discovered sessions deliver ended and stop being tracked.
    private func apply(_ entry: SessionManifestEntry) {
        let id = entry.sessionID.productSessionID
        entries[id] = entry
        guard entry.isArchived, tracked.remove(id) != nil else { return }
        let now = Date()
        continuation.yield([AgentObservation(
            sessionID: entry.sessionID, occurredAt: now, observedAt: now,
            evidence: .persistedRecord, payload: .session(.ended)
        )])
    }
}
