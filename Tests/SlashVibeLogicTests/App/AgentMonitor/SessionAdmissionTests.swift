import Foundation
import SlashVibeDomain
import Testing

/// `SessionAdmission`: the rules an ingress follows to start and stop tracking a discovered session, decided once for every agent
/// (design/read-layer.md "Unified admission and lifecycle"). The window edge itself is covered by `SessionFreshnessPolicyTests`.
@Suite struct SessionAdmissionTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)
    private let window: TimeInterval = 24 * 60 * 60
    private let session = SessionID(product: .codex, productSessionID: "s1")
    private var freshness: SessionFreshnessPolicy { SessionFreshnessPolicy(recentWindow: window) }

    // MARK: Discovery gate

    @Test(arguments: [
        (isTracked: true, agentProgramRunning: true, decision: SessionAdmission.Decision.refreshTracked),
        (isTracked: true, agentProgramRunning: false, decision: .refreshTracked),
        (isTracked: false, agentProgramRunning: true, decision: .discover),
        (isTracked: false, agentProgramRunning: false, decision: .wait),
    ])
    func trackedEntryIsRefreshedAndNewEntryFollowsAgentProgram(
        isTracked: Bool, agentProgramRunning: Bool, decision: SessionAdmission.Decision
    ) async {
        #expect(await SessionAdmission.decide(isTracked: isTracked) { agentProgramRunning } == decision)
    }

    @Test
    func agentProgramIsNotProbedForTrackedEntry() async {
        // A manifest tick re-delivers every tracked entry; probing for each would run pgrep or lsof once per session.
        let probes = ProbeCounter()
        _ = await SessionAdmission.decide(isTracked: true) {
            probes.increment()
            return true
        }
        #expect(probes.value == 0)
    }

    // MARK: Over-age eviction

    @Test(arguments: [
        (ageSeconds: 86_401.0, agentProgramRunning: true, stopsReading: true),
        (ageSeconds: 3_600.0, agentProgramRunning: true, stopsReading: false),
        (ageSeconds: 86_401.0, agentProgramRunning: false, stopsReading: false),
    ])
    func overAgeSessionStopsReadingOnlyWhileAgentProgramRuns(
        ageSeconds: TimeInterval, agentProgramRunning: Bool, stopsReading: Bool
    ) {
        let tracked = [TrackedActivity(sessionID: session, lastActivityAt: now.addingTimeInterval(-ageSeconds))]
        let expected = stopsReading ? [session] : []
        #expect(SessionAdmission.evicting(
            tracked, agentProgramRunning: agentProgramRunning, now: now, freshness: freshness) == expected)
    }

    @Test
    func unknownActivityNeverStopsReading() {
        let tracked = [TrackedActivity(sessionID: session, lastActivityAt: nil)]
        #expect(SessionAdmission.evicting(
            tracked, agentProgramRunning: true, now: now, freshness: freshness).isEmpty)
    }
}
