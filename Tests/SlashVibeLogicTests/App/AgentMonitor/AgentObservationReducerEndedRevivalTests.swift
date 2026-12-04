import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Direct reopen after `AgentObservationReducer` has ended a session.
///
/// After a session ends (source-side end / contact expiry) and is then resumed: a direct
/// event delivered by the hook relay (SessionStart / UserPromptSubmit) that is not earlier than the expiry → the ended record is reset
/// and rebuilt as a whole (old presence discarded). Direct events are distinguished by type (design/perception.md "Bookkeeping"):
/// SessionStart (.session) only builds a candidate (phantom gate), and probe .alive moves it to present;
/// non-SessionStart direct (.turn/.activity) is proof of real activity → transitions straight to present.
/// Persisted evidence (rollout rediscovery / directory-page synthesized started) must not reopen, and a repeated
/// SessionEnd stays idempotent.
@Suite struct AgentObservationReducerEndedRevivalTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "revival-session")
    private let day0 = Date(timeIntervalSince1970: 1_783_000_000)
    /// Moment of the hook event for a resume the day after eviction.
    private let day1 = Date(timeIntervalSince1970: 1_783_000_000).addingTimeInterval(24 * 60 * 60 + 60)

    private func obs(
        _ payload: AgentObservationPayload,
        at occurredAt: Date,
        evidence: AgentObservationEvidence
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: occurredAt,
            observedAt: occurredAt,
            evidence: evidence,
            payload: payload
        )
    }

    /// Yesterday's shape: a session + one completed turn (old card shows DONE), then evicted
    /// (persisted sessionEnded synthesized by ingress). Three-layer model: a direct event builds a
    /// candidate, probe .alive moves it to present, and persisted .ended writes the end.
    private func makeEndedRegistry() -> AgentPresenceIndex {
        var registry = AgentPresenceIndex()
        func feed(_ observation: AgentObservation) {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }
        feed(obs(.session(.started), at: day0, evidence: .directEvent))
        feed(obs(.turn(
            turnKey: "old-turn", parentTurnKey: nil,
            observation: .started(TurnStartObservation(taskPrompt: "Yesterday's task"))),
            at: day0.addingTimeInterval(1), evidence: .directEvent))
        feed(obs(.turn(
            turnKey: "old-turn", parentTurnKey: nil,
            observation: .completed(TurnCompletionObservation(text: "Yesterday's conclusion"))),
            at: day0.addingTimeInterval(2), evidence: .directEvent))
        // Probe .alive moves the candidate to present (refreshes the holding window).
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
                checkedAt: day0.addingTimeInterval(1.5)),
            in: registry).registry
        feed(obs(.session(.ended), at: day0.addingTimeInterval(3), evidence: .persistedRecord))
        return registry
    }

    private func expectEnded(_ registry: AgentPresenceIndex) {
        guard case .ended = registry.sessions[sessionID] else {
            Issue.record("expected ended phase")
            return
        }
    }

    @Test
    func directStartedAfterTombstoneRebuildsSession() {
        let registry = makeEndedRegistry()
        expectEnded(registry)

        // direct but occurredAt earlier than the tombstone (late traffic) → stays .stale rejected.
        let stale = AgentObservationReducer.reduce(
            obs(.session(.started), at: day0.addingTimeInterval(2.5), evidence: .directEvent),
            in: registry)
        expectEnded(stale.registry)
        #expect(stale.disposition == .ignored(.stale))

        // A repeated SessionEnd stays idempotent: the tombstone is not rewritten and the phase is still ended.
        let repeatEnd = AgentObservationReducer.reduce(
            obs(.session(.ended), at: day1, evidence: .directEvent), in: registry)
        expectEnded(repeatEnd.registry)
        #expect(repeatEnd.disposition == .ignored(.stale))

        let reduction = AgentObservationReducer.reduce(
            obs(.session(.started), at: day1, evidence: .directEvent), in: registry)

        // A session-level direct event (SessionStart) only rebuilds the candidate and writes no presence fact —
        // avoids a hook flash with no transcript producing a visible card. Reset semantics: the old turn does not revive.
        guard case .candidate(let presence, _) = reduction.registry.sessions[sessionID] else {
            Issue.record("expected re-founded discovered slot")
            return
        }
        #expect(reduction.disposition == .applied)
        #expect(presence.turns.isEmpty)
    }

    @Test
    func directPromptSubmitRebuildsSessionAndOpensNewTurn() {
        // Bug scene: the first direct event arriving after resume is UserPromptSubmit.
        let registry = makeEndedRegistry()

        let reduction = AgentObservationReducer.reduce(
            obs(.turn(
                turnKey: "new-turn", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "Today's new task"))),
                at: day1, evidence: .directEvent),
            in: registry)

        // Non-SessionStart direct (.turn = UserPromptSubmit) is proof of real activity → transitions
        // straight to present (design/perception.md "Bookkeeping"). Turn content is reduced into the present session as usual.
        // Reset semantics: the old turn does not revive, and the new turn starts.
        guard case .present(let presence, _) = reduction.registry.sessions[sessionID] else {
            Issue.record("expected re-founded present phase after direct turn revival")
            return
        }
        let mainTurn = presence.currentMainTurn
        #expect(mainTurn?.taskPrompt == "Today's new task")
        #expect(mainTurn?.state.isTerminal == false)
    }

    @Test
    func persistedStartedDoesNotReviveEndedSession() {
        let registry = makeEndedRegistry()

        // ingress rescan rediscovery / directory-page synthesized started (persisted) — even if occurredAt
        // is later than the tombstone — must not reopen (the B-era "directory page revives old card" defense).
        let reduction = AgentObservationReducer.reduce(
            obs(.session(.started), at: day1, evidence: .persistedRecord), in: registry)

        expectEnded(reduction.registry)
        #expect(reduction.disposition == .ignored(.duplicate))
    }

    @Test
    func revivedSessionMergesPersistedRolloutTraffic() {
        var registry = makeEndedRegistry()

        // hook SessionStart reaches through and rebuilds the candidate (does not go straight to present).
        registry = AgentObservationReducer.reduce(
            obs(.session(.started), at: day1, evidence: .directEvent), in: registry).registry
        guard case .candidate = registry.sessions[sessionID] else {
            Issue.record("expected discovered slot after hook revival")
            return
        }

        // persisted started synthesized by ingress rescan (occurredAt = session_meta's
        //    yesterday timestamp) → ignored as .duplicate on the discovered slot under existing rules.
        let duplicate = AgentObservationReducer.reduce(
            obs(.session(.started), at: day0, evidence: .persistedRecord), in: registry)
        #expect(duplicate.disposition == .ignored(.duplicate))
        registry = duplicate.registry

        // rollout task_started (persisted, turnKey is the same turn_id as the hook):
        //    occurredAt slightly earlier than the hook capture moment must not be dropped either (no global monotonic gate).
        let rolloutTurn = AgentObservationReducer.reduce(
            obs(.turn(
                turnKey: "new-turn", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "Today's new task"))),
                at: day1.addingTimeInterval(-0.5), evidence: .persistedRecord),
            in: registry)

        #expect(rolloutTurn.disposition == .applied)
        // persisted turn merges into the candidate (content kept, but no presence fact is written).
        guard case .candidate(let presence, _) = rolloutTurn.registry.sessions[sessionID] else {
            Issue.record("expected discovered slot after rollout merge")
            return
        }
        #expect(presence.currentMainTurn?.taskPrompt == "Today's new task")
    }
}
