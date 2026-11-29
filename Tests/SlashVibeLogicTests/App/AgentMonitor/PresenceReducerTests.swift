import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// `PresenceReducer`: the single reduction entry of the presence axis — binding guard, per-record bookkeeping, decision clock
/// (arrival timeline), tick-level wrap-up (design/perception.md "A2.1 Bookkeeping" "A2.2 Ending and
/// presence validity").
@Suite struct PresenceReducerTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "presence-reducer-session")
    private let sessionB = SessionID(product: .codex, productSessionID: "presence-reducer-b")
    private let base = Date(timeIntervalSince1970: 1_783_000_000)
    private let windowPolicy = PresenceWindowPolicy()

    private func turnStarted(_ key: String) -> AgentObservationPayload {
        .turn(turnKey: key, parentTurnKey: nil,
              observation: .started(TurnStartObservation(taskPrompt: "task")))
    }

    private func obs(
        _ payload: AgentObservationPayload,
        at offset: TimeInterval,
        evidence: AgentObservationEvidence = .directEvent
    ) -> AgentObservation {
        let time = base.addingTimeInterval(offset)
        return AgentObservation(
            sessionID: sessionID, occurredAt: time, observedAt: time,
            evidence: evidence, payload: payload)
    }

    private func aliveEvent(
        at offset: TimeInterval,
        pid: Int32 = 1,
        launchOffset: TimeInterval? = nil,
        kind: AgentProcessKind = .cliWindow
    ) -> SessionLivenessEvent {
        SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .alive(
                AgentProcessIdentity(
                    pid: pid,
                    launchTime: launchOffset.map { base.addingTimeInterval($0) },
                    kind: kind),
                reliability: .bestEffort),
            checkedAt: base.addingTimeInterval(offset))
    }

    private func registryWithWorkingTurn() -> AgentPresenceIndex {
        AgentObservationReducer.reduce(obs(turnStarted("t1"), at: 1), in: AgentPresenceIndex()).registry
    }

    // MARK: - Probe binding guard

    @Test
    func cliWindowIdentityChangeIsRejectedButClockAdvances() {
        let seeded = LivenessReducer.reduce(aliveEvent(at: 10), in: registryWithWorkingTurn()).registry
        let before = seeded[sessionID]?.presenceRow

        var next = seeded
        PresenceReducer.ingest(
            .probe(aliveEvent(at: 13, pid: 2, launchOffset: 13)), into: &next)

        // A CLI window with a changed pid does not overwrite the binding: contact and binding stay as they were.
        #expect(next[sessionID]?.presenceRow?.facts.holdContact?.contactAt == before?.facts.holdContact?.contactAt)
        #expect(next[sessionID]?.presenceRow?.liveness?.processIdentity?.pid == 1)
        // The clock still advances: a rejected probe does not freeze the global decision clock.
        #expect(next.latestInputAt == base.addingTimeInterval(13))
    }

    @Test
    func staleCheckedAtIsIgnored() {
        let seeded = LivenessReducer.reduce(aliveEvent(at: 10), in: registryWithWorkingTurn()).registry
        var next = seeded
        let ingestion = PresenceReducer.ingest(.probe(aliveEvent(at: 5)), into: &next)
        #expect(ingestion.boundHost == nil)
        #expect(next[sessionID]?.presenceRow?.facts.holdContact?.contactAt == base.addingTimeInterval(10))
        #expect(next.latestInputAt == base.addingTimeInterval(10), "a rolled-back checkedAt does not advance the clock")
    }

    @Test
    func acceptedAliveBindsAndReturnsHost() {
        var next = registryWithWorkingTurn()
        let ingestion = PresenceReducer.ingest(.probe(aliveEvent(at: 3, launchOffset: nil)), into: &next)
        #expect(ingestion.boundHost?.pid == 1)
        #expect(next[sessionID]?.presenceRow?.liveness?.processIdentity?.pid == 1)
        #expect(next[sessionID]?.presenceRow?.facts.holdContact?.contactAt == base.addingTimeInterval(3))
    }

    // MARK: - Clock and wrap-up are unified for both input kinds

    @Test
    func tickAloneShowsEndedBeyondActivityWindow() {
        // An observation input (tick) likewise triggers tick-level wrap-up: activity contact leaves the window, and the next tick converges to ended.
        var next = registryWithWorkingTurn()
        PresenceReducer.ingest(
            .tick(arrivedAt: base.addingTimeInterval(1 + windowPolicy.activityWindow)), into: &next)
        guard case .ended = next.sessions[sessionID] else {
            Issue.record("expected ended phase after tick beyond activity window")
            return
        }
    }

    @Test
    func contactIngestRefreshesActivityContactOnlyWithRecord() {
        // With a content row: contact refreshes activity contact (the presence row is established accordingly).
        var withRecord = registryWithWorkingTurn()
        PresenceReducer.ingest(
            .contact(sessionID, contactAt: base.addingTimeInterval(30), arrivedAt: base.addingTimeInterval(30)),
            into: &withRecord)
        #expect(withRecord[sessionID]?.presenceRow?.facts.activityContact?.contactAt == base.addingTimeInterval(30))

        // Without a content row: contact only advances the clock and opens no record (content rows are opened by existence declaration / activity content).
        var empty = AgentPresenceIndex()
        PresenceReducer.ingest(
            .contact(sessionID, contactAt: base.addingTimeInterval(30), arrivedAt: base.addingTimeInterval(30)),
            into: &empty)
        #expect(empty[sessionID] == nil)
        #expect(empty.latestInputAt == base.addingTimeInterval(30))
    }

    @Test
    func sourceEndIngestWritesEndAndSettles() {
        var next = registryWithWorkingTurn()
        PresenceReducer.ingest(
            .sourceEnd(sessionID, endedAt: base.addingTimeInterval(20), arrivedAt: base.addingTimeInterval(20)),
            into: &next)
        #expect(next[sessionID]?.presenceRow?.facts.endedAt == base.addingTimeInterval(20))
    }

    // MARK: - Decision-clock discipline (N3) and sweep invariant (N1)

    @Test
    func lateFactTimeDoesNotRewindJudgmentClock() {
        // The decision clock follows the arrival timeline: a contact whose fact time is earlier than the already-advanced clock does not roll it back.
        var next = registryWithWorkingTurn()
        PresenceReducer.ingest(
            .contact(sessionID, contactAt: base.addingTimeInterval(5), arrivedAt: base.addingTimeInterval(100)),
            into: &next)
        #expect(next.latestInputAt == base.addingTimeInterval(100))
        #expect(next[sessionID]?.presenceRow?.facts.activityContact?.arrivedAt == base.addingTimeInterval(100))
    }

    @Test
    func sweepingCandidateLeavesOtherVerdictsIntact() {
        // The candidate sweep only deletes never-contacted out-of-window records: the phase and display decisions of other sessions stay bit-for-bit unchanged.
        var index = registryWithWorkingTurn()
        index = AgentObservationReducer.reduce(
            AgentObservation(
                sessionID: sessionB, occurredAt: base.addingTimeInterval(0), observedAt: base.addingTimeInterval(0),
                evidence: .persistedRecord, payload: .session(.started)),
            in: index).registry
        // Probe keep-alive: the held contact of an observed session overrides the sweep tick, and the decision is unchanged after the tick.
        index = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID,
                liveness: .alive(
                    AgentProcessIdentity(pid: 7, launchTime: nil, kind: .guiApp),
                    reliability: .bestEffort),
                checkedAt: base.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 5)),
            in: index).registry
        let before = index.sessions

        PresenceReducer.ingest(
            .tick(arrivedAt: base.addingTimeInterval(AgentMonitorConstants.recentSessionWindow + 10)),
            into: &index)

        #expect(index.contentRecords[sessionB] == nil, "the out-of-window candidate is swept")
        #expect(index.sessions[sessionID] == before[sessionID], "the sweep does not change the decisions of other sessions (phase is still present)")
        #expect(index.presentPresences[sessionID] != nil)
    }
}
