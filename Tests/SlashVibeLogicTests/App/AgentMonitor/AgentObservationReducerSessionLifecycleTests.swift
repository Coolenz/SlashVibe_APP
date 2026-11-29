import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// `AgentObservationReducer` session-level lifecycle:
/// a never-contacted candidate receiving a direct ended is removed without trace, opening and retiring of a pure-direct session,
/// tombstone and completion withdrawal when an active session receives ended, late ended idempotence,
/// the alive and direct revival paths are insensitive to arrival order.
@Suite struct AgentObservationReducerSessionLifecycleTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "lifecycle-session")
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private func obs(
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

    private func reduce(_ observations: [AgentObservation], into registry: inout AgentPresenceIndex) {
        for observation in observations {
            registry = AgentObservationReducer.reduce(observation, in: registry).registry
        }
    }

    private func alive(at offset: TimeInterval) -> SessionLivenessEvent {
        SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .alive(
                AgentProcessIdentity(pid: 42, launchTime: baseTime, kind: .cliWindow),
                reliability: .bestEffort),
            checkedAt: baseTime.addingTimeInterval(offset))
    }

    @Test
    func directOnlySessionAdmitsOnActivityAndLeavesOnDirectSessionEnd() {
        var registry = AgentPresenceIndex()
        reduce([obs(turnStarted("t1"), at: 1)], into: &registry)
        #expect(registry.presentPresences[sessionID] != nil)

        reduce([obs(.session(.ended), at: 10)], into: &registry)
        #expect(registry.presentPresences[sessionID] == nil)
        guard case .ended(_, let endedAt) = registry.sessions[sessionID] else {
            Issue.record("expected ended phase after direct SessionEnd")
            return
        }
        #expect(endedAt == baseTime.addingTimeInterval(10))
    }

    @Test
    func sessionEndedOnActiveMarksEndedAndRemovesTerminalCompletion() throws {
        var registry = AgentPresenceIndex()
        reduce([obs(turnStarted("t1"), at: 1), obs(turnCompleted("t1"), at: 2)], into: &registry)
        let mainTurn = try #require(registry.presentPresences[sessionID]?.currentMainTurn)
        #expect(mainTurn.state.isTerminal)

        let ended = AgentObservationReducer.reduce(obs(.session(.ended), at: 3), in: registry)
        #expect(ended.disposition == .applied)
        #expect(ended.effects == [.removeCompletion(turnID: mainTurn.id)])
        guard case .ended(_, let endedAt) = ended.registry.sessions[sessionID] else {
            Issue.record("expected ended phase")
            return
        }
        #expect(endedAt == baseTime.addingTimeInterval(3))

        let repeated = AgentObservationReducer.reduce(obs(.session(.ended), at: 4), in: ended.registry)
        guard case .ignored = repeated.disposition else {
            Issue.record("expected repeated SessionEnd to be ignored")
            return
        }
        #expect(repeated.effects.isEmpty)
        guard case .ended(_, let repeatedEndedAt) = repeated.registry.sessions[sessionID] else {
            Issue.record("expected ended phase to survive repeated SessionEnd")
            return
        }
        #expect(repeatedEndedAt == endedAt)
    }

    @Test
    func sessionEndedOlderThanLatestAcceptedIsIgnored() {
        var registry = AgentPresenceIndex()
        reduce([obs(turnStarted("t1"), at: 5)], into: &registry)

        let late = AgentObservationReducer.reduce(obs(.session(.ended), at: 2), in: registry)
        guard case .ignored(.stale) = late.disposition else {
            Issue.record("expected stale SessionEnd to be ignored")
            return
        }
        #expect(late.registry.presentPresences[sessionID] != nil)
        #expect(late.effects.isEmpty)
    }

    @Test
    func revivalConvergesRegardlessOfAliveAndDirectOrder() throws {
        var ended = AgentPresenceIndex()
        reduce(
            [obs(turnStarted("old"), at: 1), obs(turnCompleted("old"), at: 2), obs(.session(.ended), at: 3)],
            into: &ended)
        guard case .ended = ended.sessions[sessionID] else {
            Issue.record("expected ended phase")
            return
        }

        // alive first: presence is restored as-is (old turn still there), then a direct new turn replaces the old main turn.
        var aliveFirst = LivenessReducer.reduce(alive(at: 20), in: ended).registry
        let restored = try #require(aliveFirst.presentPresences[sessionID])
        #expect(restored.turns.count == 1)
        reduce([obs(turnStarted("new"), at: 21)], into: &aliveFirst)

        // direct first: pass-through rebuild (old turn discarded), then alive binds the identity.
        var directFirst = ended
        reduce([obs(turnStarted("new"), at: 21)], into: &directFirst)
        let rebuilt = try #require(directFirst.presentPresences[sessionID])
        #expect(rebuilt.turns.count == 1)
        directFirst = LivenessReducer.reduce(alive(at: 22), in: directFirst).registry

        for registry in [aliveFirst, directFirst] {
            let presence = try #require(registry.presentPresences[sessionID])
            #expect(presence.turns.count == 1)
            guard case .working = try #require(presence.currentMainTurn).state else {
                Issue.record("expected the new turn to be the working main turn")
                return
            }
        }
    }
}
