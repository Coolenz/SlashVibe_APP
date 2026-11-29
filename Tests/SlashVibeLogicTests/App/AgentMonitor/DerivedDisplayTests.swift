import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Derived display (design/perception.md A1, "Display formula"): snapshot reads `shownPresences`
/// (display = present ∧ fresh, `now` is the index logical clock), and user-visible effects are gated by the before/after diff of the display set
/// (completion notification / completion retraction).
@Suite struct DerivedDisplayTests {

    private let sessionA = SessionID(product: .codex, productSessionID: "display-a")
    private let sessionB = SessionID(product: .codex, productSessionID: "display-b")
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)
    private let window = AgentMonitorConstants.recentSessionWindow

    private func obs(
        _ sessionID: SessionID,
        _ payload: AgentObservationPayload,
        at offset: TimeInterval,
        evidence: AgentObservationEvidence = .directEvent
    ) -> AgentObservation {
        let time = baseTime.addingTimeInterval(offset)
        return AgentObservation(
            sessionID: sessionID, occurredAt: time, observedAt: time,
            evidence: evidence, payload: payload)
    }

    private func turnStarted(_ key: String) -> AgentObservationPayload {
        .turn(turnKey: key, parentTurnKey: nil,
              observation: .started(TurnStartObservation(taskPrompt: "task")))
    }

    private func turnCompleted(_ key: String) -> AgentObservationPayload {
        .turn(turnKey: key, parentTurnKey: nil,
              observation: .completed(TurnCompletionObservation(text: "done")))
    }

    private func reduce(_ observations: [AgentObservation], into registry: inout AgentPresenceIndex) -> [AgentMonitorEffect] {
        var effects: [AgentMonitorEffect] = []
        for observation in observations {
            let reduction = AgentObservationReducer.reduce(observation, in: registry)
            registry = reduction.registry
            effects += reduction.effects
        }
        return effects
    }

    /// Displayed session with a completed turn (direct admission).
    private func shownSessionWithCompletedTurn() -> AgentPresenceIndex {
        var registry = AgentPresenceIndex()
        _ = reduce([obs(sessionA, turnStarted("t1"), at: 1), obs(sessionA, turnCompleted("t1"), at: 2)], into: &registry)
        return registry
    }

    @Test
    func snapshotHidesSessionWhoseActivityFellOutOfWindow() throws {
        var registry = shownSessionWithCompletedTurn()
        #expect(registry.shownPresences[sessionA] != nil)
        let mainTurn = try #require(registry.presentPresences[sessionA]?.currentMainTurn)

        // A is still in the probe domain (each tick alive renews the hold window): A's own tick has no content input,
        // advancing the logical clock past the window → A leaves the display set and one completion retraction is emitted; the slot is still
        // .active (the phase is just a view computed from presence facts and does not take part in the display formula).
        let clockTick = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionA,
                liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                checkedAt: baseTime.addingTimeInterval(window + 3_600)),
            in: registry)
        registry = clockTick.registry
        #expect(clockTick.effects == [.removeCompletion(turnID: mainTurn.id)])
        #expect(registry.shownPresences[sessionA] == nil)
        #expect(registry.presentPresences[sessionA] != nil)

        // Later probe ticks of other sessions do not retract again (A is no longer in the display set).
        let tick = SessionLivenessEvent(
            sessionID: sessionB, liveness: .absent(.authoritative),
            checkedAt: baseTime.addingTimeInterval(window + 3_600))
        let reduction = LivenessReducer.reduce(tick, in: registry)
        registry = reduction.registry

        #expect(registry.shownPresences[sessionA] == nil)
        #expect(registry.presentPresences[sessionA] != nil)
        #expect(reduction.effects.isEmpty)
    }

    @Test
    func retractionIsNotRepeatedOnceSessionIsAlreadyHidden() {
        var registry = shownSessionWithCompletedTurn()
        let tick = SessionLivenessEvent(
            sessionID: sessionB, liveness: .absent(.authoritative),
            checkedAt: baseTime.addingTimeInterval(window + 3_600))
        registry = LivenessReducer.reduce(tick, in: registry).registry
        #expect(registry.shownPresences[sessionA] == nil)

        // A later manifest eviction ends it: the session is no longer in the display set, so no second retraction.
        let effects = reduce(
            [obs(sessionA, .session(.ended), at: window + 7_200, evidence: .persistedRecord)],
            into: &registry)
        #expect(effects.isEmpty)
        guard case .ended = registry.sessions[sessionA] else {
            Issue.record("expected ended phase after persisted ended")
            return
        }
    }

    @Test
    func directCompletionOnHiddenCandidateIsNews() {
        var registry = AgentPresenceIndex()
        // Disk replay: the candidate carries a working turn, hidden.
        _ = reduce(
            [obs(sessionA, .session(.started), at: 0, evidence: .persistedRecord),
             obs(sessionA, turnStarted("t1"), at: 1, evidence: .persistedRecord)],
            into: &registry)
        #expect(registry.shownPresences[sessionA] == nil)

        // direct completion report: turns present and completed, the completion notification is released (display_after ∧ this one is a direct report).
        let effects = reduce([obs(sessionA, turnCompleted("t1"), at: 2)], into: &registry)
        #expect(registry.shownPresences[sessionA] != nil)
        #expect(effects.contains { if case .upsertCompletion = $0 { return true } else { return false } })
    }

    @Test
    func inferredCompletionWhileHiddenIsNotNews() {
        var registry = AgentPresenceIndex()
        let effects = reduce(
            [obs(sessionA, .session(.started), at: 0, evidence: .persistedRecord),
             obs(sessionA, turnStarted("t1"), at: 1, evidence: .persistedRecord),
             obs(sessionA, turnCompleted("t1"), at: 2, evidence: .persistedRecord)],
            into: &registry)
        #expect(registry.shownPresences[sessionA] == nil)
        #expect(!effects.contains { if case .upsertCompletion = $0 { return true } else { return false } })
    }

    @Test
    func logicalClockOnlyMovesForward() {
        var registry = shownSessionWithCompletedTurn()
        #expect(registry.latestInputAt == baseTime.addingTimeInterval(2))

        _ = reduce([obs(sessionA, .session(.started), at: -100, evidence: .persistedRecord)], into: &registry)
        #expect(registry.latestInputAt == baseTime.addingTimeInterval(2))
    }

    @Test
    func ghostCandidateIsSweptOncePastWindow() {
        // Candidates of a ghost SessionStart (no file, no probe, SessionEnd lost): probe ticks advance the logical clock
        // and after leaving the window the sweep deletes the record; candidates inside the window are kept.
        var registry = AgentPresenceIndex()
        _ = reduce([obs(sessionA, .session(.started), at: 0)], into: &registry)
        #expect(registry.contentRecords[sessionA] != nil)
        #expect(registry.shownPresences[sessionA] == nil)

        let withinWindow = SessionLivenessEvent(
            sessionID: sessionB, liveness: .absent(.authoritative),
            checkedAt: baseTime.addingTimeInterval(3_600))
        registry = LivenessReducer.reduce(withinWindow, in: registry).registry
        #expect(registry.contentRecords[sessionA] != nil)

        let pastWindow = SessionLivenessEvent(
            sessionID: sessionB, liveness: .absent(.authoritative),
            checkedAt: baseTime.addingTimeInterval(window + 1))
        registry = LivenessReducer.reduce(pastWindow, in: registry).registry
        #expect(registry.contentRecords[sessionA] == nil)
    }

    @Test
    func sweepKeepsSessionsThatWereEverInContact() {
        // A session that was once contacted is only hidden after leaving the window, and the record is kept: both "end not flipped" and reopen build on it.
        var registry = shownSessionWithCompletedTurn()
        let pastWindow = SessionLivenessEvent(
            sessionID: sessionB, liveness: .absent(.authoritative),
            checkedAt: baseTime.addingTimeInterval(window + 3_600))
        registry = LivenessReducer.reduce(pastWindow, in: registry).registry
        #expect(registry.contentRecords[sessionA] != nil)
        #expect(registry.shownPresences[sessionA] == nil)
    }
}
