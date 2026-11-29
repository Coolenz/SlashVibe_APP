import Foundation
import SlashVibeDomain

/// Claude liveness evidence source (`SessionLivenessEvidenceSource` implementation, push-based).
///
/// Joins the session ↔ transcript mapping broadcast by ingress with two probe channels by ownership (lifecycle
/// judgment is in the shared layer; this type only merges channels):
/// - **Registry holding** (channel CLI, external probe bestEffort): the registry source's raw entry snapshot exists and is parseable ∧ interactive
///   entrypoint (SDK direct-connection families `sdk-cli/ts/py` and `bg`/`daemon` kinds are filtered out directly; the judgment is in
///   `ClaudeSessionHolding`) ∧ the entry PID
///   is in the set of live claude processes (SIGKILL orphan entries are not trusted) ∧ the kernel process start time
///   is not too much later than the self-reported `startedAt` (PID reuse defense). The judgment is centralized in
///   `ClaudeSessionHolding`, shared with the jump derivation resolver.
/// - **GUI Code list membership** (channel G, authoritative): desktop app running ∧ the session's cliSessionId is in the
///   GUI store snapshot (unarchived) → the holding identity is the GUI host process (aligned with Codex GUI allow-all). The two channels
///   are decoupled; when both hit, registry holding takes priority (identity = the agent process executing that turn, making the zombie-turn check more accurate).
///
/// **Read surface**: the registry and the GUI store are not read from disk directly — the snapshot ports of the two manifest sources
/// are consumed (FSEvents event-driven freshness + TTL fallback); the per-round fresh `livePIDs` /
/// `processStartTime` are still process probes and stay in this type.
///
/// **Registry unavailable → channel narrowing**: the CLI channel self-reports `.silent` per session — sessions held by the GUI list
/// stay alive as usual (a deterministic signal, decoupled from the registry), while the other sessions merge into
/// `.frozen` (no death judgment; continuous freezing beyond the cap ends as absence), weak signals are neither admitted nor evicted,
/// and candidates wait for the registry to recover; retirement of already admitted sessions is left to ingress's 24h activity-time eviction.
/// This is a strict form of "a persisted record alone cannot prove a session is alive": without deterministic ownership evidence
/// nothing is broadcast.
///
/// **Driving**: the engine's 3s tick (Composition registers `claude.liveness`) calls `probeOnce()`
/// to produce a batch; immediate probes go through the same method. Probing is best-effort: registry unavailability is not a failure and is expressed
/// by narrowing; source unavailable narrowing = no batch this round, and the stream does not terminate.
public actor ClaudeEvidenceSource: SessionLivenessEvidenceSource, LivenessEvidenceOwner {

    /// One batch per round; consumed immediately by the consumer, and the buffer cap is only a fallback for when the consumer is absent.
    /// nonisolated: the stream is a Sendable constant, so Composition assembly can fetch the stream on any execution surface.
    public nonisolated let evidence: AsyncStream<[SessionLivenessEvidence]>
    private let continuation: AsyncStream<[SessionLivenessEvidence]>.Continuation

    private let mapping: any RolloutSessionLocationSource
    private let registrySnapshot: @Sendable () async -> (entries: [ClaudeSessionRegistryEntry], available: Bool)
    private let guiSnapshot: @Sendable () async -> (entries: [ClaudeCodeGUISessionEntry], available: Bool)
    private let appRunning: any AgentAppRunStateSource
    private let livePIDs: @Sendable () -> [Int32]
    private let processStartTime: @Sendable (pid_t) -> Date?
    private var isStarted = false
    private var isStopped = false

    public init(
        mapping: any RolloutSessionLocationSource,
        registrySnapshot: @escaping @Sendable () async -> (entries: [ClaudeSessionRegistryEntry], available: Bool),
        guiSnapshot: @escaping @Sendable () async -> (entries: [ClaudeCodeGUISessionEntry], available: Bool),
        appRunning: any AgentAppRunStateSource,
        livePIDs: @escaping @Sendable () -> [Int32],
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { ProcessStartTime.forPID($0) }
    ) {
        self.mapping = mapping
        self.registrySnapshot = registrySnapshot
        self.guiSnapshot = guiSnapshot
        self.appRunning = appRunning
        self.livePIDs = livePIDs
        self.processStartTime = processStartTime
        let (stream, continuation) = AsyncStream.makeStream(
            of: [SessionLivenessEvidence].self,
            bufferingPolicy: .bufferingNewest(4)
        )
        self.evidence = stream
        self.continuation = continuation
    }

    /// Activate (called after subscribers are ready; batches are produced only between activate/deactivate). Idempotent;
    /// reviving after the terminal state crashes directly.
    public func activate() {
        if isStopped {
            preconditionFailure("activate() after shutdown(): evidence source has terminated and cannot be revived")
        }
        isStarted = true
    }

    /// Run one probe round and post the batch onto the stream (shared entry for the engine tick and immediate probes). The batch size goes to the
    /// debug log: the only observation point for batch production cadence and empty-batch narrowing (no batch ≠ empty batch).
    public func probeOnce() async {
        guard isStarted, !isStopped else { return }
        let batch = await makeBatch()
        SlashVibeLog.log(
            "claude.liveness.probe count=\(batch.count)",
            category: .agent,
            level: .debug
        )
        continuation.yield(batch)
    }

    /// Gate deactivated: stop producing batches, keep the stream and baseline for reuse on reactivation.
    public func deactivate() {
        isStarted = false
    }

    /// Process exit path: permanently end the evidence stream.
    public func shutdown() {
        isStarted = false
        guard !isStopped else { return }
        isStopped = true
        continuation.finish()
    }

    /// Single-round evidence production (the body of `probeOnce`; test-driven surface).
    ///
    /// The two channels are merged by `ProbeMerge` (channel order = dual-holding preference: registry holding first,
    /// on a double hit it binds the agent process executing that turn, making the zombie-turn check more accurate; the GUI list comes after). Registry unavailable =
    /// the CLI channel explicitly `.silent` — after merging, GUI-reachable sessions still produce evidence, and the other sessions
    /// are frozen and omitted (silent this round).
    public func makeBatch() async -> [SessionLivenessEvidence] {
        let files = await mapping.mappedRolloutFiles()
        guard !files.isEmpty else { return [] }

        let (entries, registryAvailable) = await registrySnapshot()

        // GUI list membership: desktop app not running → the list existing still does not make sessions reachable (the GUI is not open,
        // and the user cannot work through these sessions), so take the empty set directly.
        let host = await appRunning.runningHostProcess()
        var listMembers: Set<String> = []
        if host != nil {
            let (guiEntries, guiAvailable) = await guiSnapshot()
            if guiAvailable {
                listMembers = Set(guiEntries.lazy.filter { !$0.isArchived }.map(\.cliSessionID))
            }
        }

        var holdingBySession: [String: pid_t] = [:]
        if registryAvailable {
            let livePIDSet = Set(livePIDs())
            for entry in entries {
                guard let pid = ClaudeSessionHolding.holdingPID(
                    for: entry.productSessionID,
                    entries: entries,
                    livePIDs: livePIDSet,
                    processStartTime: processStartTime
                ) else { continue }
                holdingBySession[entry.productSessionID] = pid
            }
        }

        return files.map { sessionID, url -> SessionLivenessEvidence in
            let cliResult: ProbeResult
            if registryAvailable {
                if let pid = holdingBySession[sessionID.productSessionID] {
                    cliResult = .held(
                        AgentProcessIdentity(pid: pid, launchTime: processStartTime(pid), kind: .cliWindow),
                        reliability: .bestEffort)
                } else {
                    cliResult = .absent(.bestEffort)
                }
            } else {
                cliResult = .silent
            }

            let guiResult: ProbeResult
            if let host, listMembers.contains(sessionID.productSessionID) {
                guiResult = .held(
                    AgentProcessIdentity(pid: host.pid, launchTime: host.launchTime, kind: .guiApp),
                    reliability: .authoritative)
            } else {
                guiResult = .absent(.authoritative)
            }

            let merged = ProbeMerge.merge([cliResult, guiResult])
            return SessionLivenessEvidence(sessionID: sessionID, liveness: merged)
        }
    }
}
