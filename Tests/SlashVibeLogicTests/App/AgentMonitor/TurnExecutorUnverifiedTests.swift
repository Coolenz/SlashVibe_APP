import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing

/// After an app restart a persisted turn is replayed without the hook ancestry. The turn's process is
/// unknown, so its status is ready rather than working until newer turn/activity evidence arrives.
@Suite struct TurnExecutorUnverifiedTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "replay-session")
    private let turnKey = "replay-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private func turnStart(
        evidence: AgentObservationEvidence,
        observedAt: Date
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: baseTime,
            observedAt: observedAt,
            evidence: evidence,
            payload: .turn(
                turnKey: turnKey,
                parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "run"))
            )
        )
    }

    private func toolStarted(occurredAt: Date, observedAt: Date) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: occurredAt,
            observedAt: observedAt,
            evidence: .persistedRecord,
            payload: .activity(
                turnKey: turnKey,
                observation: .tool(
                    ToolActivityObservation(
                        activityKey: "call-1",
                        update: .started(operation: .tool(name: "Bash", inputSummary: nil))
                    )
                )
            )
        )
    }

    private func presenceHeader(in registry: AgentPresenceIndex) -> AgentPresence? {
        registry.contentRecords[sessionID]?.presence
    }

    @Test
    func replayedWorkingTurnWithoutExecutorReportsReady() {
        let replayAt = baseTime.addingTimeInterval(100)
        let registry = AgentObservationReducer.reduce(
            turnStart(evidence: .persistedRecord, observedAt: replayAt),
            in: AgentPresenceIndex()
        ).registry

        let presence = presenceHeader(in: registry)
        #expect(presence?.currentMainTurn?.executorUnverifiedAt == replayAt)
        #expect(presence?.status == .ready)
    }

    @Test
    func directTurnWithoutExecutorStaysWorking() {
        let registry = AgentObservationReducer.reduce(
            turnStart(evidence: .directEvent, observedAt: baseTime),
            in: AgentPresenceIndex()
        ).registry

        let presence = presenceHeader(in: registry)
        #expect(presence?.currentMainTurn?.executorUnverifiedAt == nil)
        #expect(presence?.status == .working)
    }

    @Test
    func newerPersistedActivityRestoresWorking() {
        let replayAt = baseTime.addingTimeInterval(100)
        var registry = AgentObservationReducer.reduce(
            turnStart(evidence: .persistedRecord, observedAt: replayAt),
            in: AgentPresenceIndex()
        ).registry

        registry = AgentObservationReducer.reduce(
            toolStarted(
                occurredAt: replayAt.addingTimeInterval(1),
                observedAt: replayAt.addingTimeInterval(1)
            ),
            in: registry
        ).registry

        let presence = presenceHeader(in: registry)
        #expect(presence?.currentMainTurn?.executorUnverifiedAt == nil)
        #expect(presence?.status == .working)
    }

    @Test
    func replayedActivityOlderThanReplayKeepsReady() {
        let replayAt = baseTime.addingTimeInterval(100)
        var registry = AgentObservationReducer.reduce(
            turnStart(evidence: .persistedRecord, observedAt: replayAt),
            in: AgentPresenceIndex()
        ).registry

        registry = AgentObservationReducer.reduce(
            toolStarted(
                occurredAt: replayAt.addingTimeInterval(-10),
                observedAt: replayAt
            ),
            in: registry
        ).registry

        let presence = presenceHeader(in: registry)
        #expect(presence?.currentMainTurn?.executorUnverifiedAt == replayAt)
        #expect(presence?.status == .ready)
    }
}
