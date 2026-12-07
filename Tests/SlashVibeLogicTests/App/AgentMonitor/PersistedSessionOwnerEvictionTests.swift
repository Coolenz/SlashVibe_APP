import Foundation
import SlashVibeDomain
import Testing

/// `PersistedSessionOwner.evictStaleSessions`, the one over-age round every ingress inherits
/// (design/read-layer.md "Unified admission and lifecycle"). The decision is `SessionAdmission`; this suite covers the round
/// around it: the order of the lifecycle guard and the agent-program probe, and that only the decided sessions are stopped.
@Suite struct PersistedSessionOwnerEvictionTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)

    @Test
    func overAgeSessionIsDroppedAndFreshOrUnknownOnesAreKept() async {
        let owner = Owner(
            tracked: ["over-age": .distantPast, "fresh": .distantFuture, "unknown": nil],
            agentProgramRunning: true)
        await owner.evictStaleSessions(now: now)

        #expect(await owner.trackedKeys == ["fresh", "unknown"])
    }

    @Test
    func overAgeSessionStaysTrackedWhileNoAgentProgramRuns() async {
        let owner = Owner(tracked: ["over-age": .distantPast], agentProgramRunning: false)
        await owner.evictStaleSessions(now: now)

        #expect(await owner.trackedKeys == ["over-age"])
    }

    @Test
    func deactivatedOwnerKeepsEverySessionAndProbesNoAgentProgram() async {
        // The eviction round is registered globally and keeps running while the provider is off; the empty tracked set is what
        // keeps it from evicting or probing (pgrep, lsof, GUI process introspection) in that state.
        let owner = Owner(tracked: ["over-age": .distantPast], agentProgramRunning: true)
        await owner.deactivate()
        await owner.evictStaleSessions(now: now)

        #expect(await owner.agentProgramProbes == 0)
        #expect(await owner.trackedKeys == ["over-age"])

        await owner.activate()
        await owner.evictStaleSessions(now: now)
        #expect(await owner.trackedKeys.isEmpty)
    }
}

/// The smallest persisted owner: a tracked table keyed by product session id, a switchable agent-program state and a probe counter.
private actor Owner: PersistedSessionOwner {
    nonisolated let batches: AsyncStream<[AgentObservation]>
    private var table: [String: Date?]
    private var isTracking = true
    private var agentProgramRunning: Bool
    private(set) var agentProgramProbes = 0

    init(tracked: [String: Date?], agentProgramRunning: Bool) {
        let (stream, _) = AsyncStream.makeStream(of: [AgentObservation].self)
        batches = stream
        table = tracked
        self.agentProgramRunning = agentProgramRunning
    }

    var trackedKeys: [String] { table.keys.sorted() }

    // MARK: PersistedSessionOwner

    func isAgentProgramRunning() async -> Bool {
        agentProgramProbes += 1
        return agentProgramRunning
    }

    func trackedActivities() async -> [TrackedActivity] {
        guard isTracking else { return [] }
        return table.map {
            TrackedActivity(sessionID: SessionID(product: .codex, productSessionID: $0.key), lastActivityAt: $0.value)
        }
    }

    func stopTracking(_ sessionID: SessionID) async {
        table[sessionID.productSessionID] = nil
    }

    // MARK: MonitoringLifecycle

    func activate() async { isTracking = true }
    func deactivate() async { isTracking = false }
    func shutdown() async {}

    // MARK: RolloutSessionLocationSource

    func mappedRolloutFiles() async -> [SessionID: URL] { [:] }
}
