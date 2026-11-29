import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeApplication
import Testing

/// `AgentQuotaCoordinator` reduction and single-publish verification.
@Suite struct AgentQuotaCoordinatorTests {

    @Test func singleSourceEmitsMapForAgent() async throws {
        let source = FakeQuotaSource()
        let coordinator = AgentQuotaCoordinator(sources: [source])
        let stream = await coordinator.makeSnapshotStream()
        await coordinator.activate()

        source.emit(snapshot(agentId: "codex", percent: 42, at: t(0)))

        let map = try await firstMap(from: stream)
        #expect(map["codex"]?.primary?.usedPercent == 42)
    }

    @Test func observedAtIsMonotonicPerAgent() async throws {
        let source = FakeQuotaSource()
        let coordinator = AgentQuotaCoordinator(sources: [source])
        let stream = await coordinator.makeSnapshotStream()
        await coordinator.activate()

        // 10@0 → 80@60 → late 10@0: monotonic by observedAt takes the newer value, the old value does not overwrite.
        // Reading the terminal state once proves both halves (the new value took effect + the old value was rejected); publishes are not counted.
        source.emit(snapshot(agentId: "codex", percent: 10, at: t(0)))
        source.emit(snapshot(agentId: "codex", percent: 80, at: t(60)))
        source.emit(snapshot(agentId: "codex", percent: 10, at: t(0)))  // old value, must not overwrite
        source.emit(snapshot(agentId: "claude", percent: 7, at: t(120)))

        let map = try await mapMatching(from: stream) {
            $0["codex"]?.primary?.usedPercent == 80 && $0["claude"]?.primary?.usedPercent == 7
        }
        #expect(map["codex"]?.primary?.usedPercent == 80)
    }

    @Test func multipleAgentsMergedInOneMap() async throws {
        let codex = FakeQuotaSource()
        let claude = FakeQuotaSource()
        let coordinator = AgentQuotaCoordinator(sources: [codex, claude])
        let stream = await coordinator.makeSnapshotStream()
        await coordinator.activate()

        codex.emit(snapshot(agentId: "codex", percent: 42, at: t(0)))
        claude.emit(snapshot(agentId: "claude", percent: 7, at: t(10)))

        let map = try await mapMatching(from: stream) {
            $0["codex"]?.primary?.usedPercent == 42 && $0["claude"]?.primary?.usedPercent == 7
        }
        #expect(map["codex"]?.primary?.usedPercent == 42)
        #expect(map["claude"]?.primary?.usedPercent == 7)
    }

    @Test func newerUnavailableSnapshotOverwritesGoodValue() async throws {
        // AgentQuotaCoordinator keeps its original source-of-truth semantics: an unavailable snapshot overwrites the old value.
        // The embedded projection's last-valid-value cache lives at the DisplayCoordinator boundary, not here.
        let source = FakeQuotaSource()
        let coordinator = AgentQuotaCoordinator(sources: [source])
        let stream = await coordinator.makeSnapshotStream()
        await coordinator.activate()

        source.emit(snapshot(agentId: "codex", percent: 42, at: t(0)))
        source.emit(AgentQuotaSnapshot(
            agentId: "codex", observedAt: t(60),
            primary: nil, secondary: nil, credits: nil, planType: nil        ))

        // The stream is bufferingNewest(1) and adjacent snapshots may merge; assert on the final state, do not count items.
        let map = try await mapMatching(from: stream) { $0["codex"]?.primary == nil }
        #expect(map["codex"]?.primary == nil)
    }

    @Test func deactivateAllowsSourceSubscriptionToRestart() async throws {
        let source = FakeQuotaSource()
        let coordinator = AgentQuotaCoordinator(sources: [source])
        let stream = await coordinator.makeSnapshotStream()
        await coordinator.activate()

        source.emit(snapshot(agentId: "codex", percent: 10, at: t(0)))
        _ = try await firstMap(from: stream)

        await coordinator.deactivate()
        try await Task.sleep(for: .milliseconds(50))
        await coordinator.activate()
        source.emit(snapshot(agentId: "codex", percent: 90, at: t(60)))

        let restarted = try await firstMap(from: stream)
        #expect(restarted["codex"]?.primary?.usedPercent == 90)
    }

    // MARK: - Helpers

    private func snapshot(agentId: String, percent: Double, at observedAt: Date) -> AgentQuotaSnapshot {
        AgentQuotaSnapshot(
            agentId: agentId, observedAt: observedAt,
            primary: AgentQuotaWindow(usedPercent: percent, windowMinutes: 300, resetsAt: nil),
            secondary: nil, credits: nil, planType: "pro"        )
    }

    /// Fixed reference time to avoid Date jitter between tests.
    private func t(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + seconds)
    }

    private func firstMap(
        from stream: AsyncStream<AgentQuotaSnapshotMap>,
        timeout: TimeInterval = 3
    ) async throws -> AgentQuotaSnapshotMap {
        guard let map = await firstMapOrNil(from: stream, timeout: timeout) else {
            throw TimeoutError()
        }
        return map
    }

    private func firstMapOrNil(
        from stream: AsyncStream<AgentQuotaSnapshotMap>,
        timeout: TimeInterval
    ) async -> AgentQuotaSnapshotMap? {
        await collectMaps(from: stream, max: 1, timeout: timeout).first
    }

    /// Race against the timeout: read the stream until a map satisfying `matches` appears. The snapshot stream is
    /// bufferingNewest(1), adjacent snapshots may merge; the number received is not the contract, the final state is.
    private func mapMatching(
        from stream: AsyncStream<AgentQuotaSnapshotMap>,
        where matches: @escaping @Sendable (AgentQuotaSnapshotMap) -> Bool,
        timeout: TimeInterval = 3
    ) async throws -> AgentQuotaSnapshotMap {
        let collected = await withTaskGroup(of: AgentQuotaSnapshotMap?.self) { group in
            group.addTask {
                for await map in stream where matches(map) { return map }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
        guard let map = collected else { throw TimeoutError() }
        return map
    }

    /// Race against the timeout: read the stream up to `max` items or until `timeout`, whichever comes first.
    private func collectMaps(
        from stream: AsyncStream<AgentQuotaSnapshotMap>,
        max: Int,
        timeout: TimeInterval
    ) async -> [AgentQuotaSnapshotMap] {
        await withTaskGroup(of: [AgentQuotaSnapshotMap].self) { group in
            group.addTask {
                var out: [AgentQuotaSnapshotMap] = []
                for await map in stream {
                    out.append(map)
                    if out.count >= max { return out }
                }
                return out
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return []
            }
            let result = await group.next() ?? []
            group.cancelAll()
            return result
        }
    }

    private struct TimeoutError: Error {}
}

/// Test `AgentQuotaSource`: holds the continuation, `emit` pushes a snapshot.
private final class FakeQuotaSource: AgentQuotaSource, @unchecked Sendable {
    let snapshots: AsyncStream<AgentQuotaSnapshot>
    private let continuation: AsyncStream<AgentQuotaSnapshot>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentQuotaSnapshot.self)
        self.snapshots = stream
        self.continuation = continuation
    }

    func emit(_ snapshot: AgentQuotaSnapshot) {
        continuation.yield(snapshot)
    }
}
