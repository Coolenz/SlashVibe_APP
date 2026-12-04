import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Reducer reduction tests for the abort turn outcome.
///
/// Corresponds to design/perception.md "Abort":
/// - A working Turn receiving `.aborted` → aborted terminal + upsertCompletion
/// - hook Stop reports completed first (direct), and rollout turn_aborted (persisted) arrives later
///   → allows the completed → aborted reversal (abort-specific persisted>direct exception)
/// - a direct `.aborted` cannot override a same-layer direct completed; once abort takes effect it is not reverted
/// - on abort, remaining pending UserInput terminates as resolvedAtSource and drains
@Suite struct TurnAbortReducerTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "abort-test-session")
    private let turnKey = "abort-test-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private func observation(
        occurredAt: Date,
        evidence: AgentObservationEvidence,
        turn: TurnObservation
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: occurredAt,
            observedAt: occurredAt,
            evidence: evidence,
            payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: turn)
        )
    }

    private func makeWorkingTurn(in registry: AgentPresenceIndex) -> AgentPresenceIndex {
        let start = observation(
            occurredAt: baseTime,
            evidence: .directEvent,
            turn: .started(TurnStartObservation(taskPrompt: "run sleep"))
        )
        var result = AgentObservationReducer.reduce(start, in: registry).registry
        // A direct turn builds the candidate; the probe `.alive` turns it present.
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

    // MARK: - working → aborted

    @Test
    func workingTurnReceivingAbortedBecomesAbortedTerminal() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        let aborted = observation(
            occurredAt: baseTime.addingTimeInterval(60),
            evidence: .persistedRecord,
            turn: .aborted(TurnCompletionObservation())
        )
        let reduction = AgentObservationReducer.reduce(aborted, in: registry)
        registry = reduction.registry

        let presence = try! #require(registry.presentPresences[sessionID])
        let turn = try! #require(presence.currentMainTurn)
        #expect(turn.state == .aborted(TurnCompletion(endedAt: baseTime.addingTimeInterval(60))))
        #expect(turn.state.isTerminal)
        #expect(reduction.effects.contains(.upsertCompletion(presence: presence)))
    }

    // MARK: - completed → aborted rejudge (#16 core)

    @Test
    func completedTurnReceivingPersistedAbortedIsRejudged() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        // hook Stop arrives first (direct) → completed
        let completed = observation(
            occurredAt: baseTime.addingTimeInterval(30),
            evidence: .directEvent,
            turn: .completed(TurnCompletionObservation(text: "done"))
        )
        registry = AgentObservationReducer.reduce(completed, in: registry).registry

        // rollout turn_aborted arrives later (persisted, not earlier than the completed time) → reversed to aborted
        let aborted = observation(
            occurredAt: baseTime.addingTimeInterval(60),
            evidence: .persistedRecord,
            turn: .aborted(TurnCompletionObservation())
        )
        let reduction = AgentObservationReducer.reduce(aborted, in: registry)
        registry = reduction.registry

        let presence = try! #require(registry.presentPresences[sessionID])
        let turn = try! #require(presence.currentMainTurn)
        #expect(turn.state == .aborted(TurnCompletion(endedAt: baseTime.addingTimeInterval(60))))
        #expect(reduction.effects.contains(.upsertCompletion(presence: presence)))
    }

    // MARK: - No change of verdict (stale time / same-layer direct)

    enum NonRejudgingAbort: Sendable, CaseIterable {
        /// A late persisted aborted (earlier than the accepted time).
        case stalePersisted
        /// direct aborted cannot override same-layer direct completed (the abort exception only recognizes persisted).
        case sameTierDirect
    }

    @Test(arguments: NonRejudgingAbort.allCases)
    func completedTurnRejectsNonRejudgingAborted(row: NonRejudgingAbort) {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        // completed accepted at 30s
        let completed = observation(
            occurredAt: baseTime.addingTimeInterval(30),
            evidence: .directEvent,
            turn: .completed(TurnCompletionObservation(text: "done"))
        )
        registry = AgentObservationReducer.reduce(completed, in: registry).registry

        let abortedAt: Date
        let evidence: AgentObservationEvidence
        switch row {
        case .stalePersisted:
            abortedAt = baseTime.addingTimeInterval(20)
            evidence = .persistedRecord
        case .sameTierDirect:
            abortedAt = baseTime.addingTimeInterval(60)
            evidence = .directEvent
        }
        let reduction = AgentObservationReducer.reduce(
            observation(
                occurredAt: abortedAt,
                evidence: evidence,
                turn: .aborted(TurnCompletionObservation())
            ),
            in: registry)

        let presence = try! #require(reduction.registry.presentPresences[sessionID])
        let turn = try! #require(presence.currentMainTurn)
        guard case .completed(let completion) = turn.state else {
            Issue.record("expected completed state, got \(turn.state)")
            return
        }
        #expect(completion.text == "done")
        #expect(completion.endedAt == baseTime.addingTimeInterval(30))
        #expect(reduction.effects.isEmpty)
    }

    // MARK: - aborted is final

    @Test
    func abortedTurnIsNotRejudgedByLateCompleted() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        let aborted = observation(
            occurredAt: baseTime.addingTimeInterval(60),
            evidence: .persistedRecord,
            turn: .aborted(TurnCompletionObservation())
        )
        registry = AgentObservationReducer.reduce(aborted, in: registry).registry

        // A late completed (direct or persisted) cannot revert aborted
        let completed = observation(
            occurredAt: baseTime.addingTimeInterval(90),
            evidence: .directEvent,
            turn: .completed(TurnCompletionObservation(text: "late done"))
        )
        let reduction = AgentObservationReducer.reduce(completed, in: registry)
        registry = reduction.registry

        let presence = try! #require(registry.presentPresences[sessionID])
        let turn = try! #require(presence.currentMainTurn)
        #expect(turn.state == .aborted(TurnCompletion(endedAt: baseTime.addingTimeInterval(60))))
        #expect(reduction.effects.isEmpty)
    }

    // MARK: - aborted resolves pending user input (#15)

    @Test
    func abortedTurnResolvesPendingApprovalAndDrains() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        // PreToolUse + PermissionRequest → pending approval (scenario #15)
        let toolStarted = AgentObservation(
            sessionID: sessionID,
            occurredAt: baseTime.addingTimeInterval(10),
            observedAt: baseTime.addingTimeInterval(10),
            evidence: .directEvent,
            payload: .activity(
                turnKey: turnKey,
                observation: .tool(
                    ToolActivityObservation(
                        activityKey: "call_3",
                        update: .started(operation: .tool(name: "Bash", inputSummary: nil))
                    )
                )
            )
        )
        registry = AgentObservationReducer.reduce(toolStarted, in: registry).registry

        let approval = AgentObservation(
            sessionID: sessionID,
            occurredAt: baseTime.addingTimeInterval(10),
            observedAt: baseTime.addingTimeInterval(10),
            evidence: .directEvent,
            payload: .activity(
                turnKey: turnKey,
                observation: .userInput(
                    UserInputActivityObservation(
                        requestKey: "call_3",
                        kind: .approval,
                        update: .requested(.approval(
                            ApprovalRequestObservation(
                                toolActivityKey: "call_3",
                                responseCapability: .writeBack,
                                prompt: ApprovalPrompt(
                                    operation: .tool(name: "Bash", inputSummary: nil),
                                    reason: "curl baidu"
                                )
                            )
                        ))
                    )
                )
            )
        )
        registry = AgentObservationReducer.reduce(approval, in: registry).registry

        #expect(try! #require(registry.presentPresences[sessionID]).inputInbox.pendingApprovals.count == 1)

        // abort → pending request terminates as resolvedAtSource + drain routes
        let aborted = observation(
            occurredAt: baseTime.addingTimeInterval(60),
            evidence: .persistedRecord,
            turn: .aborted(TurnCompletionObservation())
        )
        let reduction = AgentObservationReducer.reduce(aborted, in: registry)
        registry = reduction.registry

        let presence = try! #require(registry.presentPresences[sessionID])
        #expect(presence.inputInbox.pendingApprovals.isEmpty)
        let userInputID = UserInputID(
            turnID: TurnID(sessionID: sessionID, turnKey: turnKey),
            kind: .approval,
            requestKey: "call_3"
        )
        #expect(reduction.effects.contains(.drainResponseRoutes(requestIDs: [userInputID])))
    }

    /// `.completed` keeps plan approvals pending on purpose; when the turn is later re-judged to aborted,
    /// the approval can no longer be handled and must be resolved and drained.
    @Test
    func rejudgeToAbortedResolvesPendingPlanApprovalAndDrains() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        let anchor = PlanApprovalAnchor.assistantMessage(key: "msg_plan_1")
        let planApproval = AgentObservation(
            sessionID: sessionID,
            occurredAt: baseTime.addingTimeInterval(10),
            observedAt: baseTime.addingTimeInterval(10),
            evidence: .directEvent,
            payload: .activity(
                turnKey: turnKey,
                observation: .userInput(
                    UserInputActivityObservation(
                        requestKey: anchor.key,
                        kind: .planApproval,
                        update: .requested(.planApproval(
                            PlanApprovalRequestObservation(
                                anchor: anchor,
                                responseCapability: .writeBack,
                                responseOptions: [.init(key: "approve", title: "Approve")],
                                prompt: PlanApprovalPrompt(plan: "run the plan")
                            )
                        ))
                    )
                )
            )
        )
        registry = AgentObservationReducer.reduce(planApproval, in: registry).registry
        #expect(try! #require(registry.presentPresences[sessionID]).inputInbox.pendingPlanApprovals.count == 1)

        // hook Stop first → completed; the plan approval stays pending by design.
        let completed = observation(
            occurredAt: baseTime.addingTimeInterval(30),
            evidence: .directEvent,
            turn: .completed(TurnCompletionObservation(text: "done"))
        )
        registry = AgentObservationReducer.reduce(completed, in: registry).registry
        #expect(try! #require(registry.presentPresences[sessionID]).inputInbox.pendingPlanApprovals.count == 1)

        // rollout turn_aborted later → re-judged; the pending plan approval must be resolved and drained.
        let aborted = observation(
            occurredAt: baseTime.addingTimeInterval(60),
            evidence: .persistedRecord,
            turn: .aborted(TurnCompletionObservation())
        )
        let reduction = AgentObservationReducer.reduce(aborted, in: registry)
        registry = reduction.registry

        let presence = try! #require(registry.presentPresences[sessionID])
        #expect(presence.inputInbox.pendingPlanApprovals.isEmpty)
        let userInputID = UserInputID(
            turnID: TurnID(sessionID: sessionID, turnKey: turnKey),
            kind: .planApproval,
            requestKey: anchor.key
        )
        #expect(reduction.effects.contains(.drainResponseRoutes(requestIDs: [userInputID])))
    }
}
