import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Agent quota runtime source-of-truth reducer (Application layer).
///
/// Subscribes to the snapshot streams of each `AgentQuotaSource`, keeps the snapshot with the latest `observedAt` per `agentId`,
/// and does one consolidated publish (`AgentQuotaSnapshotMap`) per ingest, following the
/// "one mutation, one publish" rule (docs/architecture/state-and-data-flow.md).
///
/// No fallback: when a source stream terminates, that agent is no longer updated and the UI badge is hidden (no downgraded value is published).
public actor AgentQuotaCoordinator {

    /// Codex agentId (same value as `CodexIPCQuotaPayloadParser.agentId`); used for UI lookup.
    public static let codexAgentID = "codex"

    /// Claude Code agentId (same value as `ClaudeStatusLineQuotaParser.agentID`); used for UI lookup.
    public static let claudeCodeAgentID = "claude-code"

    private let sources: [AgentQuotaSource]
    private var latestByAgent: [String: AgentQuotaSnapshot] = [:]
    private var snapshotContinuations: [UUID: AsyncStream<AgentQuotaSnapshotMap>.Continuation] = [:]
    private var tasks: [Task<Void, Never>] = []
    private var isStopped = false
    private var acceptsSnapshots = true

    public init(sources: [AgentQuotaSource]) {
        self.sources = sources
    }

    /// Subscribes to all sources and starts reducing. Idempotent; reviving after the terminal state crashes directly.
    public func activate() {
        if isStopped {
            preconditionFailure("activate() after shutdown(): quota coordinator has terminated and cannot be revived")
        }
        acceptsSnapshots = true
        // `AgentQuotaSource.snapshots` is a reusable single-continuation stream. On deactivation, keep the
        // sole consumer, to avoid the problem where cancelling the old iterator and re-attaching causes events to be
        // swallowed by the old iterator and never reach the new one.
        guard tasks.isEmpty else { return }
        for source in sources {
            let task = Task { [weak self] in
                for await snapshot in source.snapshots {
                    guard let self else { return }
                    await self.ingest(snapshot)
                }
            }
            tasks.append(task)
        }
    }

    /// Gated deactivation: pauses reduction (keeps the sole source consumer), and keeps the current reduced value and the outward
    /// snapshot stream so it can be reactivated. Underlying sources are deactivated separately by the runtime.
    public func deactivate() async {
        acceptsSnapshots = false
    }

    /// Exit path: cancels subscriptions and finishes all outward streams. Idempotent.
    public func shutdown() async {
        isStopped = true
        acceptsSnapshots = false
        let tasks = tasks
        self.tasks.removeAll()
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        for (_, continuation) in snapshotContinuations { continuation.finish() }
        snapshotContinuations.removeAll()
    }

    /// Outward snapshot stream (multiple subscribers); a subscriber receives the current map on subscribe, then one copy per ingest.
    public func makeSnapshotStream() -> AsyncStream<AgentQuotaSnapshotMap> {
        let id = UUID()
        let initial = AgentQuotaSnapshotMap(latestByAgent)
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            snapshotContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSnapshotContinuation(id) }
            }
            if !initial.byAgent.isEmpty {
                continuation.yield(initial)
            }
        }
    }

    public func currentSnapshotMap() -> AgentQuotaSnapshotMap {
        AgentQuotaSnapshotMap(latestByAgent)
    }

    private func removeSnapshotContinuation(_ id: UUID) {
        snapshotContinuations.removeValue(forKey: id)
    }

    // MARK: - Ingest

    /// Reduces one snapshot: take the latest observedAt per agentId, merge, then publish once.
    public func ingest(_ snapshot: AgentQuotaSnapshot) {
        guard acceptsSnapshots, !isStopped else { return }
        if let existing = latestByAgent[snapshot.agentId],
           existing.observedAt > snapshot.observedAt {
            // Older value (out-of-order replay): keep existing, do not publish.
            return
        }
        latestByAgent[snapshot.agentId] = snapshot
        publish()
    }

    private func publish() {
        let map = AgentQuotaSnapshotMap(latestByAgent)
        for (_, continuation) in snapshotContinuations {
            continuation.yield(map)
        }
    }
}
