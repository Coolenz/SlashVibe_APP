import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Cross-evidence-source pairing regression of the rollout `item_completed` tool item and the hook `PreToolUse`.
///
/// Since 0.158 code-mode, the only rollout carrier of command completion is the tool-family item (id = inner
/// `exec-<uuid>`, the same namespace as hook `PreToolUse.tool_use_id`), with evidence
/// `.persistedRecord`; the row is established by the hook direct frame. Covers three orderings:
/// - hook started arrives first, rollout ended later → the row is closed in place.
/// - rollout ended arrives first (terminalsWaitingForStart stash), hook started later
///   → the row is built directly with the terminal state.
/// - the item arrives after the turn already completed → the late terminal is let through (design/reduction.md "A4 General reduction invariants"), and the row is still closed.
@Suite struct CodexRolloutToolCompletionPairingTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "pairing-test-session")
    private let turnKey = "pairing-test-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private func turnObservation(
        _ turn: TurnObservation, at time: Date, evidence: AgentObservationEvidence
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID, occurredAt: time, observedAt: time, evidence: evidence,
            payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: turn))
    }

    private func toolObservation(
        _ key: String, _ update: ToolActivityUpdate, at time: Date,
        evidence: AgentObservationEvidence
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID, occurredAt: time, observedAt: time, evidence: evidence,
            payload: .activity(turnKey: turnKey, observation: .tool(
                ToolActivityObservation(activityKey: key, update: update))))
    }

    private func pairedTool(in registry: AgentPresenceIndex) -> ToolActivity? {
        guard let presence = registry.presentPresences[sessionID],
              let turn = presence.currentMainTurn else { return nil }
        for activity in turn.activityLog.activities {
            if case .tool(let tool) = activity, tool.id.activityKey == "exec-98b7e2ab" {
                return tool
            }
        }
        return nil
    }

    private func sessionWithRunningHookTool() -> AgentPresenceIndex {
        var registry = AgentPresenceIndex()
        registry = AgentObservationReducer.reduce(
            turnObservation(
                .started(TurnStartObservation(taskPrompt: "investigate quota")),
                at: baseTime, evidence: .directEvent),
            in: registry).registry
        registry = AgentObservationReducer.reduce(
            toolObservation(
                "exec-98b7e2ab", .started(operation: .shell(command: "git status --short")),
                at: baseTime.addingTimeInterval(1), evidence: .directEvent),
            in: registry).registry
        return registry
    }

    @Test
    func hookStartedThenRolloutEndedClosesRunningTool() {
        let registry = sessionWithRunningHookTool()
        #expect(pairedTool(in: registry)?.state == .running)

        let closed = AgentObservationReducer.reduce(
            toolObservation("exec-98b7e2ab", .ended, at: baseTime.addingTimeInterval(5),
                            evidence: .persistedRecord),
            in: registry)

        let tool = try! #require(pairedTool(in: closed.registry))
        #expect(tool.state == .ended(at: baseTime.addingTimeInterval(5)))
    }

    @Test
    func rolloutEndedBeforeHookStartedCreatesAlreadyClosedTool() {
        var registry = AgentPresenceIndex()
        registry = AgentObservationReducer.reduce(
            turnObservation(
                .started(TurnStartObservation(taskPrompt: "investigate quota")),
                at: baseTime, evidence: .directEvent),
            in: registry).registry

        // Ended arrives first: stashed, the row does not exist yet.
        let stashed = AgentObservationReducer.reduce(
            toolObservation("exec-98b7e2ab", .ended, at: baseTime.addingTimeInterval(5),
                            evidence: .persistedRecord),
            in: registry)
        registry = stashed.registry
        #expect(pairedTool(in: registry) == nil)

        // started arrives later: the row is built directly with the stashed terminal state, without passing through running.
        let started = AgentObservationReducer.reduce(
            toolObservation(
                "exec-98b7e2ab", .started(operation: .shell(command: "git status --short")),
                at: baseTime.addingTimeInterval(1), evidence: .directEvent),
            in: registry)

        let tool = try! #require(pairedTool(in: started.registry))
        #expect(tool.state == .ended(at: baseTime.addingTimeInterval(5)))
    }

    @Test
    func rolloutEndedArrivingAfterTurnCompletionStillClosesTool() {
        var registry = sessionWithRunningHookTool()
        registry = AgentObservationReducer.reduce(
            turnObservation(
                .completed(TurnCompletionObservation(text: "done")),
                at: baseTime.addingTimeInterval(10), evidence: .directEvent),
            in: registry).registry
        // .completed does not force-close (waits for the late result); the row stays running.
        #expect(pairedTool(in: registry)?.state == .running)

        let closed = AgentObservationReducer.reduce(
            toolObservation("exec-98b7e2ab", .ended, at: baseTime.addingTimeInterval(11),
                            evidence: .persistedRecord),
            in: registry)

        let tool = try! #require(pairedTool(in: closed.registry))
        #expect(tool.state == .ended(at: baseTime.addingTimeInterval(11)))
    }

    @Test
    func rolloutFailedItemMarksToolFailed() {
        let registry = sessionWithRunningHookTool()

        let failed = AgentObservationReducer.reduce(
            toolObservation("exec-98b7e2ab", .failed(text: nil),
                            at: baseTime.addingTimeInterval(5), evidence: .persistedRecord),
            in: registry)

        let tool = try! #require(pairedTool(in: failed.registry))
        #expect(tool.state == .failed(at: baseTime.addingTimeInterval(5), summary: nil))
    }
}
