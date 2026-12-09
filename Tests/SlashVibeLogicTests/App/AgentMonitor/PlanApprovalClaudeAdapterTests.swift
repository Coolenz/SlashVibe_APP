import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Regression tests for the adapter parsing of Claude `ExitPlanMode` and the `HookToolPermissionBinder` binding.
///
/// Covers:
/// - PermissionRequest(ExitPlanMode) blocking → writeBack with four options, with or without a plan body in `tool_input`;
///   fireAndForget → sourceOnly with no options.
/// - PostToolUse(ExitPlanMode) → tool ended + planApproval resolvedAtSource (idempotent close).
/// - PreToolUse(ExitPlanMode) → tool activity only, no plan approval emitted (plan approval is emitted by PermissionRequest).
/// - binder: a Claude plan approval matches PreToolUse by anchor.toolName, rewrites anchor.key to
///   tool_use_id and keeps toolName; the real id of a Codex assistantMessage is not rewritten.
@Suite struct PlanApprovalClaudeAdapterTests {

    private let sessionID = SessionID(product: .claudeCode, productSessionID: "claude-plan-session")
    private let turnKey = "claude-plan-turn"
    private let capturedAt = Date(timeIntervalSince1970: 1_783_000_000)

    private func context() -> HookInvocationContext {
        let json = """
        {"bundle_identifier":"com.apple.Terminal","captured_at":"2026-01-01T00:00:00Z","cwd":"/tmp/fixture","parent_pid":4242,"term_program":"Apple_Terminal","term_session_id":"s1","tmux_pane":"","tty":""}
        """
        return try! JSONDecoder().decode(HookInvocationContext.self, from: Data(json.utf8))
    }

    private func adapt(_ json: String, frameID: String, deliveryMode: DeliveryMode) -> [AgentObservation] {
        let result = ClaudeObservationAdapter.observations(
            frameID: frameID,
            payload: Data(json.utf8),
            context: context(),
            deliveryMode: deliveryMode,
            observedAt: capturedAt
        )
        switch result {
        case .success(let observations): return observations
        case .failure(let rejection):
            Issue.record("adapter rejected frame: \(rejection)")
            return []
        }
    }

    private func planApprovalRequest(_ observations: [AgentObservation]) -> PlanApprovalRequestObservation? {
        for observation in observations {
            guard case .activity(_, .userInput(let ui)) = observation.payload,
                  case .requested(.planApproval(let plan)) = ui.update else { continue }
            return plan
        }
        return nil
    }

    private func resolvedPlanApprovalKey(_ observations: [AgentObservation]) -> String? {
        for observation in observations {
            guard case .activity(_, .userInput(let ui)) = observation.payload,
                  case .resolved(.resolvedAtSource) = ui.update,
                  ui.kind == .planApproval else { continue }
            return ui.requestKey
        }
        return nil
    }

    // MARK: - PermissionRequest

    /// blocking → writeBack with four options; fireAndForget → sourceOnly with no options. Both anchors
    /// are unbound toolActivity (waiting for the binder to rewrite with the PreToolUse tool_use_id).
    enum PlanPermissionDelivery: Sendable, CaseIterable {
        case blocking
        case fireAndForget

        var deliveryMode: DeliveryMode {
            switch self {
            case .blocking: return .blocking
            case .fireAndForget: return .fireAndForget
            }
        }
    }

    @Test(arguments: PlanPermissionDelivery.allCases)
    func permissionRequestExitPlanModeCapabilityFollowsDeliveryMode(delivery: PlanPermissionDelivery) {
        let json = """
        {"hook_event_name":"PermissionRequest","session_id":"\(sessionID.productSessionID)","prompt_id":"\(turnKey)","tool_name":"ExitPlanMode","tool_input":{"plan":"# plan\\n1. step"}}
        """
        let observations = adapt(json, frameID: "frame-1", deliveryMode: delivery.deliveryMode)

        let plan = try! #require(planApprovalRequest(observations))
        #expect(plan.anchor == .toolActivity(key: HookToolPermissionBinder.unboundRequestKey(frameID: "frame-1"), toolName: "ExitPlanMode"))
        switch delivery {
        case .blocking:
            #expect(plan.responseCapability == .writeBack)
            #expect(plan.responseOptions.map(\.key) == ["auto", "manual", "revise", "reject"])
            #expect(plan.responseOptions.map(\.allowsFeedback) == [false, false, true, false])
            #expect(plan.prompt.plan == "# plan\n1. step")
        case .fireAndForget:
            #expect(plan.responseCapability == .sourceOnly)
            #expect(plan.responseOptions.isEmpty)
        }
    }

    /// The frame as claude CLI 2.1.337 sends it: `tool_input` is empty, because the plan stays in Claude Code's own plan
    /// file (design/agents/claude.md "Plan approval"). Dropped here, the request never reaches a surface and the user is
    /// never told that the agent waits for a decision.
    @Test(.bug(id: "claude-exit-plan-mode-frame-without-plan-body",
               "a plan approval request is dropped when the frame carries no plan body"))
    func permissionRequestExitPlanModeWithEmptyToolInputStillBecomesARequestWithoutAPlanBody() {
        let json = """
        {"hook_event_name":"PermissionRequest","session_id":"\(sessionID.productSessionID)","prompt_id":"\(turnKey)","permission_mode":"plan","effort":{"level":"medium"},"tool_name":"ExitPlanMode","tool_input":{}}
        """
        let observations = adapt(json, frameID: "frame-1", deliveryMode: .blocking)

        let plan = try! #require(planApprovalRequest(observations))
        #expect(plan.prompt.plan == nil)
        #expect(plan.responseCapability == .writeBack)
        #expect(plan.responseOptions.map(\.key) == ["auto", "manual", "revise", "reject"])
        #expect(plan.anchor == .toolActivity(key: HookToolPermissionBinder.unboundRequestKey(frameID: "frame-1"), toolName: "ExitPlanMode"))
    }

    // MARK: - PostToolUse

    @Test
    func postToolUseExitPlanModeEmitsToolEndedAndPlanApprovalResolvedAtSource() {
        let json = """
        {"hook_event_name":"PostToolUse","session_id":"\(sessionID.productSessionID)","prompt_id":"\(turnKey)","tool_name":"ExitPlanMode","tool_use_id":"toolu_01","tool_input":{"plan":"# plan"},"tool_response":{}}
        """
        let observations = adapt(json, frameID: "frame-1", deliveryMode: .blocking)

        // tool ended + planApproval resolvedAtSource (idempotent close of the native approval path).
        #expect(observations.count == 2)
        #expect(resolvedPlanApprovalKey(observations) == "toolu_01")
    }

    // MARK: - PreToolUse

    @Test
    func preToolUseExitPlanModeEmitsToolActivityOnly() {
        let json = """
        {"hook_event_name":"PreToolUse","session_id":"\(sessionID.productSessionID)","prompt_id":"\(turnKey)","tool_name":"ExitPlanMode","tool_use_id":"toolu_01","tool_input":{"plan":"# plan"}}
        """
        let observations = adapt(json, frameID: "frame-1", deliveryMode: .blocking)

        // PreToolUse only emits tool started; plan approval is emitted by PermissionRequest and is not brought forward here.
        #expect(observations.count == 1)
        guard case .activity(_, .tool(let toolObs)) = observations[0].payload else {
            Issue.record("expected tool observation")
            return
        }
        #expect(toolObs.activityKey == "toolu_01")
        #expect(planApprovalRequest(observations) == nil)
    }

    // MARK: - HookToolPermissionBinder

    private func binderObservation(
        sessionID: SessionID = SessionID(product: .claudeCode, productSessionID: "claude-plan-session"),
        turnKey: String,
        payload: TurnActivityObservation
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID, occurredAt: capturedAt, observedAt: capturedAt,
            evidence: .directEvent, payload: .activity(turnKey: turnKey, observation: payload)
        )
    }

    private func preToolExitPlanMode(_ activityKey: String) -> AgentObservation {
        binderObservation(turnKey: turnKey, payload: .tool(ToolActivityObservation(
            activityKey: activityKey,
            update: .started(operation: .tool(name: "ExitPlanMode", inputSummary: nil))
        )))
    }

    private func claudeOptions() -> [PlanApprovalResponseOption] {
        [.init(key: "auto", title: "Auto mode"),
         .init(key: "manual", title: "Manual approval"),
         .init(key: "revise", title: "Tell Claude what to change", allowsFeedback: true),
         .init(key: "reject", title: "Reject")]
    }

    private func unboundPlanApproval(frameID: String, toolName: String) -> AgentObservation {
        let requestKey = HookToolPermissionBinder.unboundRequestKey(frameID: frameID)
        let request = UserInputRequestObservation.planApproval(
            PlanApprovalRequestObservation(
                anchor: .toolActivity(key: requestKey, toolName: toolName),
                responseCapability: .writeBack,
                responseOptions: claudeOptions(),
                prompt: PlanApprovalPrompt(plan: "# plan")
            )
        )
        return binderObservation(turnKey: turnKey, payload: .userInput(UserInputActivityObservation(
            requestKey: requestKey, kind: .planApproval, update: .requested(request)
        )))
    }

    private func boundPlanApproval(_ observations: [AgentObservation]) -> PlanApprovalRequestObservation? {
        for observation in observations {
            guard case .activity(_, .userInput(let ui)) = observation.payload,
                  case .requested(.planApproval(let plan)) = ui.update else { continue }
            return plan
        }
        return nil
    }

    @Test
    func claudePlanApprovalBindsToPreToolUseActivityKeyPreservingToolName() {
        var binder = HookToolPermissionBinder()

        let out = binder.apply([
            preToolExitPlanMode("toolu_01"),
            unboundPlanApproval(frameID: "frame-1", toolName: "ExitPlanMode")
        ])

        let plan = try! #require(boundPlanApproval(out))
        // anchor.key is rewritten to PreToolUse's tool_use_id, toolName is kept.
        #expect(plan.anchor == .toolActivity(key: "toolu_01", toolName: "ExitPlanMode"))
        // requestKey is rewritten in sync.
        #expect(out.compactMap(extractRequestKey).contains("toolu_01"))
    }

    private func extractRequestKey(_ observation: AgentObservation) -> String? {
        guard case .activity(_, .userInput(let ui)) = observation.payload else { return nil }
        return ui.requestKey
    }
}
