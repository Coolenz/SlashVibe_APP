import Foundation
import SlashVibeDomain

/// The evidence source of every agent (design/mechanisms.md "Liveness evidence source protocol"): the lifecycle, one batch per probe
/// round, and the merge of the agent's channels at the outlet.
///
/// The agent supplies two things and writes no evidence source of its own: the sessions of a round (`targets`), and a `ChannelProbe`.
/// `targets` is read on every round, so it follows the ingress: a deactivated ingress lists nothing and the round yields an empty batch.
public actor MergingEvidenceSource: SessionLivenessEvidenceSource, LivenessEvidenceOwner {

    /// One batch per round; consumed immediately by the consumer, and the buffer cap is only a fallback for when the consumer is absent.
    /// nonisolated: the stream is a Sendable constant, so Composition assembly can fetch the stream on any execution surface.
    public nonisolated let evidence: AsyncStream<[SessionLivenessEvidence]>
    private let continuation: AsyncStream<[SessionLivenessEvidence]>.Continuation

    private let targets: @Sendable () async -> [LivenessProbeTarget]
    private let probe: any ChannelProbe
    /// Names the agent's round in the debug log, for example `claude.liveness`.
    private let logLabel: String
    private var isStarted = false
    private var isStopped = false

    public init(
        targets: @escaping @Sendable () async -> [LivenessProbeTarget],
        probe: any ChannelProbe,
        logLabel: String
    ) {
        self.targets = targets
        self.probe = probe
        self.logLabel = logLabel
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

    /// Gate deactivated: stop producing batches, keep the stream for reuse on reactivation.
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

    /// Run one probe round and post the batch onto the stream (shared entry for the engine tick and immediate probes). The batch size
    /// goes to the debug log: the observation point for batch production cadence and empty-batch narrowing.
    public func probeOnce() async {
        guard isStarted, !isStopped else { return }
        let batch = await makeBatch()
        SlashVibeLog.log(
            "\(logLabel).probe count=\(batch.count)",
            category: .agent,
            level: .debug
        )
        continuation.yield(batch)
    }

    /// Single-round evidence production (the body of `probeOnce`; test-driven surface). A round with no target yields an empty batch:
    /// nothing is admitted and nothing is evicted.
    public func makeBatch() async -> [SessionLivenessEvidence] {
        let targets = await targets()
        guard !targets.isEmpty else { return [] }
        return await probe.probe(targets).map { result in
            SessionLivenessEvidence(sessionID: result.sessionID, liveness: result.liveness)
        }
    }
}
