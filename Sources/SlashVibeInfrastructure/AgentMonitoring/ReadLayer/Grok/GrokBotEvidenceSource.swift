import Foundation
import SlashVibeDomain

/// Liveness evidence of Grok Bot sessions: Grok Bot running → all tracked bots are held by the GUI;
/// not running → absent. Bots hidden/removed in the sidebar have already been untracked by `GrokBotIngress` and do not appear here.
public actor GrokBotEvidenceSource: SessionLivenessEvidenceSource, LivenessEvidenceOwner {

    public nonisolated let evidence: AsyncStream<[SessionLivenessEvidence]>
    private let continuation: AsyncStream<[SessionLivenessEvidence]>.Continuation
    private let ingress: GrokBotIngress
    private let appRunning: any AgentAppRunStateSource
    private var isStarted = false

    public init(ingress: GrokBotIngress, appRunning: any AgentAppRunStateSource) {
        self.ingress = ingress
        self.appRunning = appRunning
        (evidence, continuation) = AsyncStream.makeStream(of: [SessionLivenessEvidence].self)
    }

    public func activate() async { isStarted = true }
    public func deactivate() async { isStarted = false }
    public func shutdown() async {
        isStarted = false
        continuation.finish()
    }

    public func probeOnce() async {
        guard isStarted else { return }
        let targets = await ingress.livenessTargets()
        guard !targets.isEmpty else { return }
        let host = await appRunning.runningHostProcess()
        // Only one GUI channel: Grok Bot running means holding (same criterion as the Codex GUI channel).
        let result: ProbeResult = host.map {
            .held(AgentProcessIdentity(pid: $0.pid, launchTime: $0.launchTime, kind: .guiApp), reliability: .authoritative)
        } ?? .absent(.authoritative)
        let batch = targets.map { target in
            SessionLivenessEvidence(sessionID: target.sessionID, liveness: ProbeMerge.merge([result]))
        }
        continuation.yield(batch)
    }
}
