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
///   Turns are not replayed: a turn in progress when SlashVibe restarts waits for the next live frame to fill it in (see design/agents/opencode.md,
///   "Record reading").
///
/// Driving: the manifest stream (`OpenCodeSessionIndexOwner`) updates entries; the engine tick calls `refresh()` to read holding records.
public actor OpenCodeSessionIngress: PersistedSessionOwner {
    public nonisolated let batches: AsyncStream<[AgentObservation]>
    private let continuation: AsyncStream<[AgentObservation]>.Continuation

    private let index: OpenCodeSessionIndexOwner
    private let viewers: OpenCodeViewerRegistry
    private let admission = SessionFreshnessPolicy()
    private var entries: [String: SessionManifestEntry] = [:]
    /// Sessions discovered through manifest pairing; liveness evidence covers only these sessions.
    private var tracked: Set<String> = []
    private var consumer: Task<Void, Never>?
    private var isStarted = false
    private var isStopped = false

    public init(index: OpenCodeSessionIndexOwner, viewers: OpenCodeViewerRegistry) {
        self.index = index
        self.viewers = viewers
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

    public func evictStaleSessions(now: Date) async {
        guard isStarted, !isStopped else { return }
        for id in tracked {
            guard let activity = entries[id]?.lastActivityAt, admission.windowStale(activity, now: now) else { continue }
            tracked.remove(id)
        }
    }

    /// Engine tick: discover sessions from the manifest and keep re-issuing jump anchors for sessions that are "tracked ∪ shown by a TUI".
    ///
    /// Manifest discovery only populates sessions inside the session database; sessions rebuilt by live frames are not in the manifest
    /// and can only get an anchor from the fact that "a TUI is showing it", so the two sources are unioned.
    /// The anchor is issued every tick: when a session is swept out of the window, or reopened by a live frame after ending, the content record is rebuilt whole
    /// and the anchor is lost with it, then restored on the next tick; identical anchors are ignored by the reducer as duplicates.
    public func refresh(now: Date = Date()) async {
        guard isStarted, !isStopped else { return }
        let records = await viewers.liveRecords()
        var batch: [AgentObservation] = []
        if !records.isEmpty {
            for (id, entry) in entries where !entry.isArchived && !tracked.contains(id) {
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

/// OpenCode liveness evidence source: two criteria composed into one channel (design/agents/opencode.md "Resources").
/// - Background service process absent → all `absent(authoritative)` (service killed means all sessions are absent, design/agents/opencode.md "Perception");
/// - A live TUI exists (including one parked on the home page) → all discovered sessions `held(bestEffort)`, with the identity being
///   that session's holding TUI (the one showing it first, otherwise the most recently switching TUI, the same rule as jump TUI selection);
///   terminal recognizability takes no part in the judgment — unrecognizable only means no anchor (heldWithoutAnchor), and the holding
///   fact still holds;
/// - Service running but no TUI → `absent(bestEffort)`: the service is resident, and treating "service running" as holding would leave
///   all sessions within 24 h on the island; such sessions are present only through the activity validity window of live activity.
/// The turn executor is the relay's parent process (the background service); when the service is killed, working turns are judged aborted by the zombie-turn check (design/agents/opencode.md "Perception").
public actor OpenCodeEvidenceSource: SessionLivenessEvidenceSource, LivenessEvidenceOwner {
    public nonisolated let evidence: AsyncStream<[SessionLivenessEvidence]>
    private let continuation: AsyncStream<[SessionLivenessEvidence]>.Continuation
    private let mapping: any RolloutSessionLocationSource
    private let viewers: OpenCodeViewerRegistry
    private let serviceRunning: @Sendable () -> Bool
    private var isStarted = false
    private var isStopped = false

    public init(
        mapping: any RolloutSessionLocationSource,
        viewers: OpenCodeViewerRegistry,
        serviceRunning: @escaping @Sendable () -> Bool
    ) {
        self.mapping = mapping
        self.viewers = viewers
        self.serviceRunning = serviceRunning
        let (stream, continuation) = AsyncStream.makeStream(
            of: [SessionLivenessEvidence].self,
            bufferingPolicy: .bufferingNewest(4)
        )
        self.evidence = stream
        self.continuation = continuation
    }

    public func activate() {
        if isStopped { preconditionFailure("activate() after shutdown(): evidence source has terminated and cannot be revived") }
        isStarted = true
    }

    public func deactivate() {
        isStarted = false
    }

    public func shutdown() {
        isStarted = false
        guard !isStopped else { return }
        isStopped = true
        continuation.finish()
    }

    public func probeOnce() async {
        guard isStarted, !isStopped else { return }
        continuation.yield(await makeBatch())
    }

    public func makeBatch() async -> [SessionLivenessEvidence] {
        let sessions = await mapping.mappedRolloutFiles().keys
        guard !sessions.isEmpty else { return [] }
        let running = serviceRunning()
        // The holding identity follows the same rule as jump TUI selection (the one showing it first → most recent switch), but ignores terminal recognizability
        // — terminal unrecognizability only affects the anchor, and the holding fact still holds.
        let holders: [OpenCodeViewerRecord] = running
            ? await viewers.liveRecords().sorted { $0.updatedAt > $1.updatedAt }
            : []
        return sessions.map { sessionID in
            let result: ProbeResult
            if !running {
                result = .absent(.authoritative)
            } else if let holder = holders.first(where: { $0.sessionID == sessionID.productSessionID })
                ?? holders.first {
                result = .held(
                    AgentProcessIdentity(
                        pid: holder.pid,
                        launchTime: Date(timeIntervalSince1970: holder.startedAt / 1_000),
                        kind: .cliWindow
                    ),
                    reliability: .bestEffort
                )
            } else {
                result = .absent(.bestEffort)
            }
            return SessionLivenessEvidence(sessionID: sessionID, liveness: ProbeMerge.merge([result]))
        }
    }
}

/// Background service process probe: `pgrep -f "opencode serve"` (the TUI and `opencode run` are the same binary,
/// distinguishable only by arguments). pgrep exit code 1 = no match.
public struct OpenCodeServiceDetector: Sendable {
    public init() {}

    public func isRunning() -> Bool {
        guard let output = ClaudeProcessDetector.shellOutput(
            executableURL: URL(fileURLWithPath: "/usr/bin/pgrep"),
            arguments: ["-f", "opencode serve"]
        ) else { return false }
        return !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
