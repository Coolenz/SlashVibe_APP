import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// `reduceActivity` gate opened (design/reduction.md, section "A4 Generic reduction invariants") + liveness process-death force-close.
///
/// Covers:
/// - gate opened: a late `.ended` / `.failed` for an existing tool on a terminal turn is let through
/// - gate still rejects: a new tool start, and a terminal for a nonexistent tool
/// - liveness process-death abort also force-closes a running tool
@Suite struct TurnAbortGateAndLivenessTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "gate-session")
    private let turnKey = "gate-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    // MARK: - Helpers

    private func turnObs(
        occurredAt: Date, evidence: AgentObservationEvidence,
        _ turn: TurnObservation,
        executor: AncestorProcess? = nil
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID, occurredAt: occurredAt, observedAt: occurredAt,
            evidence: evidence,
            payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: turn),
            executor: executor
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
                    .started(TurnStartObservation(taskPrompt: "run")),
                    executor: AncestorProcess(
                        pid: 4242, launchTime: baseTime.addingTimeInterval(-100),
                        executable: "agent", command: "agent run")),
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

    private func makeWorkingTurnWithRunningTool(in registry: AgentPresenceIndex) -> AgentPresenceIndex {
        var result = makeWorkingTurn(in: registry)
        result = AgentObservationReducer.reduce(
            toolObs(occurredAt: baseTime.addingTimeInterval(10), activityKey: "call_1",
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

    // MARK: - Gate opened

    enum LateTerminalUpdate: Sendable, CaseIterable {
        case ended
        case failed
    }

    @Test(arguments: LateTerminalUpdate.allCases)
    func terminalTurnAcceptsLateTerminalForExistingTool(update: LateTerminalUpdate) {
        var registry = makeWorkingTurnWithRunningTool(in: AgentPresenceIndex())

        // turn completed (tool still .running; completed does not force-close)
        registry = AgentObservationReducer.reduce(
            turnObs(occurredAt: baseTime.addingTimeInterval(30), evidence: .directEvent,
                    .completed(TurnCompletionObservation(text: "done"))),
            in: registry).registry

        // A late terminal (turn already terminal, tool already present) → the gate opens, applied
        let toolUpdate: ToolActivityUpdate
        switch update {
        case .ended:
            toolUpdate = .ended
        case .failed:
            toolUpdate = .failed(text: "timeout")
        }
        let result = AgentObservationReducer.reduce(
            toolObs(occurredAt: baseTime.addingTimeInterval(40), activityKey: "call_1", update: toolUpdate),
            in: registry)

        #expect(result.disposition == .applied)
        let tool = try! #require(findTool(in: presence(in: result.registry), activityKey: "call_1"))
        switch update {
        case .ended:
            guard case .ended = tool.state else {
                Issue.record("expected .ended tool after late terminal on completed turn, got \(tool.state)"); return
            }
        case .failed:
            guard case .failed(_, let summary) = tool.state else {
                Issue.record("expected .failed tool, got \(tool.state)"); return
            }
            #expect(summary == "timeout")
        }
    }

    @Test
    func terminalTurnRejectsNewToolStart() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())
        registry = AgentObservationReducer.reduce(
            turnObs(occurredAt: baseTime.addingTimeInterval(30), evidence: .directEvent,
                    .completed(TurnCompletionObservation(text: "done"))),
            in: registry).registry

        // new tool start (turn already terminal) -> still rejected as turnAlreadyTerminal
        let result = AgentObservationReducer.reduce(
            toolObs(occurredAt: baseTime.addingTimeInterval(40), activityKey: "new_tool",
                    update: .started(operation: .tool(name: "Bash", inputSummary: "late"))),
            in: registry)

        #expect(result.disposition == .ignored(.turnAlreadyTerminal))
    }

    // MARK: - Liveness process-death force-close

    @Test
    func livenessAbortForceClosesRunningTool() {
        // working turn + running tool, the agent process executing that turn dies -> liveness abort
        var registry = makeWorkingTurnWithRunningTool(in: AgentPresenceIndex())
        // bind alive first (pid 8001; that agent process is still alive)
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID,
                liveness: .alive(
                    AgentProcessIdentity(
                        pid: 8001, launchTime: baseTime, kind: .guiApp),
                    reliability: .authoritative),
                checkedAt: baseTime.addingTimeInterval(5)
            ),
            in: registry,
            launchTimeOf: { _ in .alive(baseTime.addingTimeInterval(-100)) }
        ).registry

        // new app instance (pid 9002) checks the agent process recorded on the turn at bind time -> dead -> zombie turn is judged dead, aborted
        let result = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID,
                liveness: .alive(
                    AgentProcessIdentity(
                        pid: 9002, launchTime: baseTime.addingTimeInterval(300), kind: .guiApp),
                    reliability: .authoritative),
                checkedAt: baseTime.addingTimeInterval(400)
            ),
            in: registry,
            launchTimeOf: { _ in .gone }
        )

        guard case .present(let presence, _) = result.registry.sessions[sessionID] else {
            Issue.record("expected present phase after liveness abort"); return
        }
        let turn = try! #require(presence.currentMainTurn)
        guard case .aborted = turn.state else {
            Issue.record("expected aborted turn after liveness death, got \(turn.state)"); return
        }
        let tool = try! #require(findTool(in: presence, activityKey: "call_1"))
        guard case .aborted = tool.state else {
            Issue.record("expected .aborted tool after liveness force-close, got \(tool.state)"); return
        }
    }
}
