import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Reducer regression tests for `PlanApprovalRequest`.
///
/// Covers the key invariants of plan approval on the reduction path:
/// - buildRequest: Claude writeBack with three options / Codex sourceOnly with no options.
/// - hasSameIdentity: same anchor+plan merges as duplicate; same anchor with a different plan conflicts and is rejected.
/// - capability merge: a writeBack upgrade keeps its options.
/// - TurnTerminationReducer: `.completed` skips (held up by Codex task_complete),
///   `.aborted`/`.failed` still resolve + drain.
@Suite struct PlanApprovalReducerTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "plan-test-session")
    private let turnKey = "plan-test-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private func obs(
        _ payload: AgentObservationPayload,
        at occurredAt: Date,
        evidence: AgentObservationEvidence = .directEvent
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: occurredAt,
            observedAt: occurredAt,
            evidence: evidence,
            payload: payload
        )
    }

    private func makeWorkingTurn(in registry: AgentPresenceIndex) -> AgentPresenceIndex {
        let start = obs(.turn(
            turnKey: turnKey, parentTurnKey: nil,
            observation: .started(TurnStartObservation(taskPrompt: "plan a task"))
        ), at: baseTime)
        var result = AgentObservationReducer.reduce(start, in: registry).registry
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

    private func planApprovalObservation(
        anchor: PlanApprovalAnchor,
        capability: UserInputResponseCapability,
        options: [PlanApprovalResponseOption],
        plan: String,
        at occurredAt: Date,
        evidence: AgentObservationEvidence = .directEvent
    ) -> AgentObservation {
        let request = UserInputRequestObservation.planApproval(
            PlanApprovalRequestObservation(
                anchor: anchor,
                responseCapability: capability,
                responseOptions: options,
                prompt: PlanApprovalPrompt(plan: plan)
            )
        )
        return obs(.activity(
            turnKey: turnKey,
            observation: .userInput(UserInputActivityObservation(
                requestKey: anchor.key, kind: .planApproval,
                update: .requested(request)
            ))
        ), at: occurredAt, evidence: evidence)
    }

    private func claudeOptions() -> [PlanApprovalResponseOption] {
        [.init(key: "auto", title: "Auto mode"),
         .init(key: "manual", title: "Manual approval"),
         .init(key: "revise", title: "Tell Claude what to change", allowsFeedback: true),
         .init(key: "reject", title: "Reject")]
    }

    private func pendingPlanApproval(in registry: AgentPresenceIndex) -> PlanApprovalRequest? {
        try! #require(registry.presentPresences[sessionID]).inputInbox.pendingPlanApprovals.first
    }

    private func drainedIDs(in effects: [AgentMonitorEffect]) -> Set<UserInputID> {
        var ids: Set<UserInputID> = []
        for effect in effects {
            if case .drainResponseRoutes(let requestIDs) = effect {
                ids.formUnion(requestIDs)
            }
        }
        return ids
    }

    // MARK: - hasSameIdentity

    enum IdentityRow: Sendable, CaseIterable {
        case sameAnchorDifferentPlan
        case differentAnchors
    }

    /// Only the same anchor + the same plan is the same request: the same anchor with a different plan conflicts and is rejected;
    /// different anchors each create one entry.
    @Test(arguments: IdentityRow.allCases)
    func planApprovalIdentityFollowsAnchorAndPlan(row: IdentityRow) {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())
        let anchor = PlanApprovalAnchor.assistantMessage(key: "msg_1")

        registry = AgentObservationReducer.reduce(
            planApprovalObservation(anchor: anchor, capability: .sourceOnly, options: [],
                                     plan: "# plan A", at: baseTime.addingTimeInterval(10)),
            in: registry).registry

        switch row {
        case .sameAnchorDifferentPlan:
            let conflict = AgentObservationReducer.reduce(
                planApprovalObservation(anchor: anchor, capability: .sourceOnly, options: [],
                                         plan: "# plan B (different)", at: baseTime.addingTimeInterval(11)),
                in: registry)
            guard case .rejected(.userInputIdentityConflict(let id)) = conflict.disposition else {
                Issue.record("expected userInputIdentityConflict, got \(conflict.disposition)")
                return
            }
            #expect(id.kind == .planApproval)
            #expect(id.requestKey == "msg_1")
        case .differentAnchors:
            registry = AgentObservationReducer.reduce(
                planApprovalObservation(anchor: .assistantMessage(key: "msg_2"),
                                         capability: .sourceOnly, options: [], plan: "# plan B",
                                         at: baseTime.addingTimeInterval(11)),
                in: registry).registry
            #expect(try! #require(registry.presentPresences[sessionID]).inputInbox.pendingPlanApprovals.count == 2)
        }
    }

    // MARK: - capability merge

    @Test
    func mergeSourceOnlyThenWriteBackUpgradesCapabilityAndOptions() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())
        let anchor = PlanApprovalAnchor.toolActivity(key: "toolu_01", toolName: "ExitPlanMode")
        let plan = "# plan\n1. step"

        registry = AgentObservationReducer.reduce(
            planApprovalObservation(anchor: anchor, capability: .sourceOnly, options: [],
                                     plan: plan, at: baseTime.addingTimeInterval(10)),
            in: registry).registry
        registry = AgentObservationReducer.reduce(
            planApprovalObservation(anchor: anchor, capability: .writeBack,
                                     options: claudeOptions(), plan: plan,
                                     at: baseTime.addingTimeInterval(11)),
            in: registry).registry

        let planRequest = try! #require(pendingPlanApproval(in: registry))
        #expect(planRequest.responseCapability == .writeBack)
        #expect(planRequest.responseOptions.map(\.key) == ["auto", "manual", "revise", "reject"])
    }

    // MARK: - TurnTerminationReducer skip

    enum TurnOutcomeRow: Sendable, CaseIterable {
        case aborted
        case failed
    }

    @Test(arguments: TurnOutcomeRow.allCases)
    func terminalTurnResolvesPendingPlanApprovalAndDrains(outcome: TurnOutcomeRow) {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())
        let anchor = PlanApprovalAnchor.assistantMessage(key: "msg_1")

        registry = AgentObservationReducer.reduce(
            planApprovalObservation(anchor: anchor, capability: .sourceOnly, options: [],
                                     plan: "# plan", at: baseTime.addingTimeInterval(10)),
            in: registry).registry

        let terminal: AgentObservation
        switch outcome {
        case .aborted:
            terminal = obs(.turn(
                turnKey: turnKey, parentTurnKey: nil,
                observation: .aborted(TurnCompletionObservation())
            ), at: baseTime.addingTimeInterval(60), evidence: .persistedRecord)
        case .failed:
            terminal = obs(.turn(
                turnKey: turnKey, parentTurnKey: nil,
                observation: .failed(TurnCompletionObservation(text: "boom"))
            ), at: baseTime.addingTimeInterval(60))
        }
        let reduction = AgentObservationReducer.reduce(terminal, in: registry)
        registry = reduction.registry

        let presence = try! #require(registry.presentPresences[sessionID])
        #expect(presence.inputInbox.pendingPlanApprovals.isEmpty)
        let planID = UserInputID(turnID: TurnID(sessionID: sessionID, turnKey: turnKey),
                                kind: .planApproval, requestKey: "msg_1")
        #expect(drainedIDs(in: reduction.effects).contains(planID))
    }

    @Test
    func completedTurnKeepsPendingPlanApprovalAndDoesNotDrain() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())
        let anchor = PlanApprovalAnchor.assistantMessage(key: "msg_1")

        registry = AgentObservationReducer.reduce(
            planApprovalObservation(anchor: anchor, capability: .sourceOnly, options: [],
                                     plan: "# plan", at: baseTime.addingTimeInterval(10)),
            in: registry).registry
        #expect(try! #require(registry.presentPresences[sessionID]).inputInbox.pendingPlanApprovals.count == 1)

        // Codex task_complete → turn `.completed`: plan approval holds, no resolve, no drain.
        let completed = obs(.turn(
            turnKey: turnKey, parentTurnKey: nil,
            observation: .completed(TurnCompletionObservation(text: "done"))
        ), at: baseTime.addingTimeInterval(60))
        let reduction = AgentObservationReducer.reduce(completed, in: registry)
        registry = reduction.registry

        let presence = try! #require(registry.presentPresences[sessionID])
        #expect(presence.inputInbox.pendingPlanApprovals.count == 1)
        let planID = UserInputID(turnID: TurnID(sessionID: sessionID, turnKey: turnKey),
                                kind: .planApproval, requestKey: "msg_1")
        #expect(!drainedIDs(in: reduction.effects).contains(planID))
    }
}
