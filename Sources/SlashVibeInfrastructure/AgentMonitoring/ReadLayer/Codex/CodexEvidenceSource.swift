import Foundation
import SlashVibeDomain

/// Codex liveness evidence source (`SessionLivenessEvidenceSource` implementation, push-based).
///
/// Combines three things to produce per-session evidence (lifecycle judgment is in the shared layer; this type only merges
/// channels):
/// - `RolloutSessionLocationSource` (broadcast by ingress): session → rollout file path.
/// - `CodexReachabilityDetector` (probe memo): the GUI host process (channel G) + lsof +
///   TTY-filtered window-holding detection (channel CLI), sharing the same probe as the ingress reachability gate.
/// - `ProcessStartTime`: reads the process start time (used for the CLI holding identity).
///
/// **Driving**: the engine's 3s tick (Composition registers `codex.liveness`) calls `probeOnce()`
/// to produce a batch; immediate probes on app activation / Island open go through the same method (actor-serialized, mutually
/// exclusive with the tick). Semantics (scan domain = tool reachability domain):
/// - **GUI open** → all unarchived sessions are held by the GUI host (authoritative, idle baseline), **the GUI takes precedence and
///   the CLI is ignored** — the two signal sets do not conflict.
/// - **CLI only** → window holders get the CLI identity (external probe bestEffort, kernel start time filled by
///   `ProcessStartTime.forPID`), and the rest are `.absent(.authoritative)` (the absence
///   clearing cadence follows the declared reliability, thresholds in `ProbeSignalReliability`).
/// - **All tools off** → all `.absent`.
///
/// Probing is best-effort: a CLI window detection failure is treated as no window (`lsof` can jitter, tolerated by the extra interval of the
/// holding window); source unavailable narrowing = no batch this round, and the stream does not terminate.
public actor CodexEvidenceSource: SessionLivenessEvidenceSource, LivenessEvidenceOwner {

    /// One batch per round; consumed immediately by the consumer (evidence reduction), and the buffer cap is only a fallback for when the consumer is absent.
    /// nonisolated: the stream is a Sendable constant, so Composition assembly can fetch the stream on any execution surface.
    public nonisolated let evidence: AsyncStream<[SessionLivenessEvidence]>
    private let continuation: AsyncStream<[SessionLivenessEvidence]>.Continuation

    private let mapping: any RolloutSessionLocationSource
    private let reachability: CodexReachabilityDetector
    private let processStartTime: @Sendable (pid_t) -> Date?
    private var isStarted = false
    private var isStopped = false

    public init(
        mapping: any RolloutSessionLocationSource,
        reachability: CodexReachabilityDetector,
        processStartTime: @escaping @Sendable (pid_t) -> Date? = { ProcessStartTime.forPID($0) }
    ) {
        self.mapping = mapping
        self.reachability = reachability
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
            "codex.liveness.probe count=\(batch.count)",
            category: .agent,
            level: .debug
        )
        continuation.yield(batch)
    }

    /// Gate deactivated: stop producing batches, keep the stream and cache for reuse on reactivation.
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

    /// Single-round evidence production (the body of `probeOnce`; test-driven surface). Source unavailable narrowing = "no batch"
    /// beyond the empty batch is expressed by the caller; this implementation is best-effort and always produces output.
    ///
    /// The two channels are merged by `ProbeMerge` (channel order = GUI first: GUI open makes all unarchived sessions
    /// reachable (idle baseline) and CLI holding does not conflict with it; when the GUI is closed, window holding takes over). The CLI
    /// holding identity is the agent process executing that turn, with no risk of cross-host misjudgment.
    public func makeBatch() async -> [SessionLivenessEvidence] {
        let files = await mapping.mappedRolloutFiles()
        guard !files.isEmpty else { return [] }

        let snapshot = await reachability.snapshot()
        let host = snapshot.guiHost

        // Window-holding judgment (TTY filter — a resident app-server without a TTY holding an fd is a resource cache,
        // not "a window open waiting for input").
        var pidByPath: [String: pid_t] = [:]
        for window in snapshot.windows {
            pidByPath[window.rolloutURL.standardizedFileURL.path] = window.pid
        }

        return files.map { sessionID, url -> SessionLivenessEvidence in
            let guiResult: ProbeResult
            if let host {
                guiResult = .held(
                    AgentProcessIdentity(pid: host.pid, launchTime: host.launchTime, kind: .guiApp),
                    reliability: .authoritative)
            } else {
                guiResult = .absent(.authoritative)
            }
            let cliResult: ProbeResult
            if let pid = pidByPath[url.standardizedFileURL.path] {
                cliResult = .held(
                    AgentProcessIdentity(pid: pid, launchTime: processStartTime(pid), kind: .cliWindow),
                    reliability: .bestEffort)
            } else {
                cliResult = .absent(.authoritative)
            }

            let merged = ProbeMerge.merge([guiResult, cliResult])
            return SessionLivenessEvidence(sessionID: sessionID, liveness: merged)
        }
    }
}
