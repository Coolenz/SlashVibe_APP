import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Regression tests for the PresenceStatus priority of `PlanApprovalRequest` and for `UserInputActivity`
/// `markResponseRouteUnavailable`.
///
/// - PresenceStatus: a plan approval projects to `.needsApproval`, with priority above question
///   (`PresenceStatus.init(turn:)` checks pendingPlanApprovals first and then nextQuestion).
/// - markResponseRouteUnavailable: when a writeBack plan approval has its write-back capability revoked,
///   it degrades to sourceOnly and clears options (the init invariant requires sourceOnly options to be empty);
///   it is a no-op when already sourceOnly or already resolved.
@Suite struct PlanApprovalPresenceStatusTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "plan-status-session")
    private let turnKey = "plan-status-turn"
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
        anchor: PlanApprovalAnchor, capability: UserInputResponseCapability,
        options: [PlanApprovalResponseOption], plan: String, at occurredAt: Date
    ) -> AgentObservation {
        let request = UserInputRequestObservation.planApproval(
            PlanApprovalRequestObservation(
                anchor: anchor, responseCapability: capability,
                responseOptions: options, prompt: PlanApprovalPrompt(plan: plan)
            )
        )
        return obs(.activity(
            turnKey: turnKey,
            observation: .userInput(UserInputActivityObservation(
                requestKey: anchor.key, kind: .planApproval, update: .requested(request)
            ))
        ), at: occurredAt)
    }

    private func questionObservation(key: String, at occurredAt: Date) -> AgentObservation {
        let request = UserInputRequestObservation.question(
            QuestionRequestObservation(
                anchor: .toolActivity(key: key),
                responseCapability: .writeBack,
                prompt: QuestionPromptObservation(questions: [
                    QuestionItemObservation(questionKey: "q1", text: "which?", answerMode: .freeText)
                ])
            )
        )
        return obs(.activity(
            turnKey: turnKey,
            observation: .userInput(UserInputActivityObservation(
                requestKey: key, kind: .question, update: .requested(request)
            ))
        ), at: occurredAt)
    }

    private func claudeOptions() -> [PlanApprovalResponseOption] {
        [.init(key: "auto", title: "Auto mode"),
         .init(key: "manual", title: "Manual approval"),
         .init(key: "revise", title: "Tell Claude what to change", allowsFeedback: true),
         .init(key: "reject", title: "Reject")]
    }

    // MARK: - PresenceStatus priority

    @Test
    func planApprovalWinsOverQuestionForStatus() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        registry = AgentObservationReducer.reduce(
            planApprovalObservation(anchor: .assistantMessage(key: "msg_plan"),
                                     capability: .sourceOnly, options: [],
                                     plan: "# plan", at: baseTime.addingTimeInterval(10)),
            in: registry).registry
        registry = AgentObservationReducer.reduce(
            questionObservation(key: "call_Q1", at: baseTime.addingTimeInterval(11)),
            in: registry).registry

        // plan approval priority is above question → .needsApproval, not .needsAnswer.
        #expect(try! #require(registry.presentPresences[sessionID]).status == .needsApproval)
    }

    @Test
    func questionAloneProjectsToNeedsAnswer() {
        var registry = makeWorkingTurn(in: AgentPresenceIndex())

        registry = AgentObservationReducer.reduce(
            questionObservation(key: "call_Q1", at: baseTime.addingTimeInterval(10)),
            in: registry).registry

        #expect(try! #require(registry.presentPresences[sessionID]).status == .needsAnswer)
    }

    // MARK: - markResponseRouteUnavailable

    private func makePlanApprovalActivity(
        capability: UserInputResponseCapability,
        options: [PlanApprovalResponseOption]
    ) -> UserInputActivity {
        let turnID = TurnID(sessionID: sessionID, turnKey: turnKey)
        let request = PlanApprovalRequest(
            id: UserInputID(turnID: turnID, kind: .planApproval, requestKey: "toolu_01"),
            requestedAt: baseTime.addingTimeInterval(10),
            anchor: .toolActivity(key: "toolu_01", toolName: "ExitPlanMode"),
            responseCapability: capability,
            prompt: PlanApprovalPrompt(plan: "# plan\n1. step"),
            responseOptions: options
        )
        return UserInputActivity(request: .planApproval(request))
    }

    @Test
    func markRouteUnavailableDowngradesWriteBackToSourceOnlyAndClearsOptions() {
        var activity = makePlanApprovalActivity(capability: .writeBack, options: claudeOptions())

        let changed = activity.markResponseRouteUnavailable()

        #expect(changed == true)
        guard case .planApproval(let downgraded) = activity.request else {
            Issue.record("expected planApproval request")
            return
        }
        #expect(downgraded.responseCapability == .sourceOnly)
        #expect(downgraded.responseOptions.isEmpty)
    }

}
