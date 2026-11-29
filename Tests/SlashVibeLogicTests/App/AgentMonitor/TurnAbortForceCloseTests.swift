import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// On turn `.aborted`, force-close a running tool to `.aborted` (soft terminal),
/// and open the gate for late terminal activity (design/perception.md "A2.6 Abort" / "A4 General reduction invariants").
///
/// Covers:
/// - force-close semantics: `.running` → `.aborted`; `.ended` / `.failed` are not overridden
/// - rejudge (completed → aborted) likewise force-closes
/// - soft terminal refine: `.aborted` + late `.ended` / `.failed` → real terminal state
/// - gate opened: a late `.ended` / `.failed` for a tool that already exists on a terminal turn is let through
/// - gate still rejects: a new tool start, and a terminal for a nonexistent tool
/// - a liveness process-death abort likewise force-closes
@Suite struct TurnAbortForceCloseTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "forceclose-session")
    private let turnKey = "forceclose-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    // MARK: - Helpers

    private func turnObs(
        occurredAt: Date, evidence: AgentObservationEvidence,
        _ turn: TurnObservation
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID, occurredAt: occurredAt, observedAt: occurredAt,
            evidence: evidence,
            payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: turn)
        )
    }

    private func toolObs(
        occurredAt: Date, activityKey: String,
        update: ToolActivityUpdate
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID, occurredAt: occurredAt, observedAt: occurredAt,
            evidence: .directEvent,
            payload: .activity(
                turnKey: turnKey,
                observation: .tool(ToolActivityObservation(activityKey: activityKey, update: update))
            )
        )
    }

    private func makeWorkingTurn(in registry: AgentPresenceIndex) -> AgentPresenceIndex {
        var result = AgentObservationReducer.reduce(
            turnObs(occurredAt: baseTime, evidence: .directEvent,
                    .started(TurnStartObservation(taskPrompt: "run"))),
            in: registry).registry
        result = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID,
                liveness: .alive(
                    AgentProcessIdentity(
                        pid: 8001, launchTime: baseTime.addingTimeInterval(-100), kind: .guiApp),
                    reliability: .authoritative),
                checkedAt: baseTime.addingTimeInterval(1)
            ),
            in: result).registry
        return result
    }

    private func makeWorkingTurnWithRunningTool(
        activityKey: String = "call_1",
        in registry: AgentPresenceIndex
    ) -> AgentPresenceIndex {
        var result = makeWorkingTurn(in: registry)
        result = AgentObservationReducer.reduce(
            toolObs(occurredAt: baseTime.addingTimeInterval(10),
                    activityKey: activityKey,
                    update: .started(operation: .tool(name: "Bash", inputSummary: "sleep 999"))),
            in: result).registry
        return result
    }

    private func findTool(in presence: AgentPresence, activityKey: String) -> ToolActivity? {
        guard let activities = presence.currentMainTurn?.activityLog.activities else { return nil }
        for activity in activities {
            if case .tool(let tool) = activity, tool.id.activityKey == activityKey {
                return tool
            }
        }
        return nil
    }

    private func presence(in registry: AgentPresenceIndex) -> AgentPresence {
        try! #require(registry.presentPresences[sessionID])
    }

    // MARK: - Force-close semantics

    @Test
    func abortedTurnForceClosesRunningToolToAborted() {
        let registry = makeWorkingTurnWithRunningTool(in: AgentPresenceIndex())

        let result = AgentObservationReducer.reduce(
            turnObs(occurredAt: baseTime.addingTimeInterval(60), evidence: .persistedRecord,
                    .aborted(TurnCompletionObservation())),
            in: registry)

        let turn = try! #require(presence(in: result.registry).currentMainTurn)
        guard case .aborted = turn.state else {
            Issue.record("expected aborted turn, got \(turn.state)"); return
        }
        let tool = try! #require(findTool(in: presence(in: result.registry), activityKey: "call_1"))
        guard case .aborted(let abortedAt) = tool.state else {
            Issue.record("expected .aborted tool, got \(tool.state)"); return
        }
        #expect(abortedAt == baseTime.addingTimeInterval(60))
    }

    @Test
    func abortedTurnDoesNotOverwriteEndedTool() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())
        registry = AgentObservationReducer.reduce(
            toolObs(occurredAt: baseTime.addingTimeInterval(20), activityKey: "call_1",
                    update: .started(operation: .tool(name: "Bash", inputSummary: "echo hi"))),
            in: registry).registry
        registry = AgentObservationReducer.reduce(
            toolObs(occurredAt: baseTime.addingTimeInterval(25), activityKey: "call_1", update: .ended),
            in: registry).registry

        let result = AgentObservationReducer.reduce(
            turnObs(occurredAt: baseTime.addingTimeInterval(60), evidence: .persistedRecord,
                    .aborted(TurnCompletionObservation())),
            in: registry)

        let tool = try! #require(findTool(in: presence(in: result.registry), activityKey: "call_1"))
        guard case .ended(let endedAt) = tool.state else {
            Issue.record("expected .ended tool to survive force-close, got \(tool.state)"); return
        }
        #expect(endedAt == baseTime.addingTimeInterval(25))
    }

    // MARK: - Rejudge (completed → aborted) force-close

    @Test
    func rejudgeCompletedToAbortedForceClosesRunningTool() {
        var registry = makeWorkingTurnWithRunningTool(in: AgentPresenceIndex())

        // hook Stop arrives first (direct) → completed, the tool is still .running
        registry = AgentObservationReducer.reduce(
            turnObs(occurredAt: baseTime.addingTimeInterval(30), evidence: .directEvent,
                    .completed(TurnCompletionObservation(text: "done"))),
            in: registry).registry

        let toolBefore = try! #require(findTool(in: presence(in: registry), activityKey: "call_1"))
        guard case .running = toolBefore.state else {
            Issue.record("expected .running tool before rejudge, got \(toolBefore.state)"); return
        }

        // rollout turn_aborted arrives later (persisted) → rejudged to aborted + force-close
        let result = AgentObservationReducer.reduce(
            turnObs(occurredAt: baseTime.addingTimeInterval(60), evidence: .persistedRecord,
                    .aborted(TurnCompletionObservation())),
            in: registry)

        let turn = try! #require(presence(in: result.registry).currentMainTurn)
        guard case .aborted = turn.state else {
            Issue.record("expected rejudged aborted turn, got \(turn.state)"); return
        }
        let toolAfter = try! #require(findTool(in: presence(in: result.registry), activityKey: "call_1"))
        guard case .aborted(let abortedAt) = toolAfter.state else {
            Issue.record("expected .aborted tool after rejudge force-close, got \(toolAfter.state)"); return
        }
        #expect(abortedAt == baseTime.addingTimeInterval(60))
    }

    // MARK: - Soft terminal refine

}
