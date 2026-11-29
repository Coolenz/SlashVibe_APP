import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// HookToolPermissionBinder: concurrent binding semantics of PreToolUse → PermissionRequest.
///
/// Covers the root cause of the observed deadlock: parallel PermissionRequests come from independent relay connections,
/// and frame arrival order across connections is not guaranteed. The binder must match by (toolName, operation content) rather than pure FIFO,
/// and when nothing matches it keeps the unbound writeBack identity (never reject the whole frame, otherwise the blocking hook shields the
/// provider's native approval → the user has no way to approve).
@Suite struct HookToolPermissionBinderTests {

    // MARK: - Parallel requests (observed deadlock scenario)

    @Test
    func parallelPermissionsBindByContentNotArrivalOrder() {
        var binder = HookToolPermissionBinder()
        // Codex GUI parallel escalation: two different git commands. PermissionRequests arrive out of order.
        let preA = preTool("call_A", "git clone repo-A")
        let preB = preTool("call_B", "git clone repo-B")
        let permB = permission(frameID: "frame-B", command: "git clone repo-B")
        let permA = permission(frameID: "frame-A", command: "git clone repo-A")

        let first = binder.apply([preA, preB])
        #expect(requestKeys(in: first) == [])

        // The later Permission arrives first: it must bind to the PreToolUse with matching content, no FIFO cross-binding.
        let outB = binder.apply([permB])
        let boundB = requestKeys(in: outB)
        #expect(boundB == ["call_B"])

        let outA = binder.apply([permA])
        #expect(requestKeys(in: outA) == ["call_A"])
    }

    enum UnboundArrival: Sendable, CaseIterable {
        case preToolUseMissing
        case preToolUseArrivesLater
    }

    /// The PreToolUse frame is still on another connection and has not arrived: the whole frame must not be rejected. writeBack capability comes from
    /// the blocking deliveryMode, independent of binding → it must be kept; a late PreToolUse only queues,
    /// and does not take away the identity of the already delivered unbound request.
    @Test(arguments: UnboundArrival.allCases)
    func unboundPermissionStaysApprovableWithWriteBackCapability(arrival: UnboundArrival) {
        var binder = HookToolPermissionBinder()
        let perm = permission(frameID: "frame-X", command: "git clone repo-X")

        let out = binder.apply([perm])
        #expect(out.count == 1)

        guard case .activity(_, .userInput(let ui)) = out[0].payload else {
            Issue.record("expected userInput observation")
            return
        }
        #expect(ui.requestKey == HookToolPermissionBinder.unboundRequestKey(frameID: "frame-X"))
        guard case .requested(.approval(let approval)) = ui.update else {
            Issue.record("expected approval request")
            return
        }
        // The writeBack capability comes from the blocking deliveryMode, unrelated to binding → must be kept.
        #expect(approval.responseCapability == .writeBack)

        if case .preToolUseArrivesLater = arrival {
            let after = binder.apply([preTool("call_X", "git clone repo-X")])
            #expect(requestKeys(in: after) == [])
        }
    }

    // MARK: - Same-content requests (the same command run twice)

    @Test
    func identicalCommandsBindFifoWithinEqualContentGroup() {
        var binder = HookToolPermissionBinder()
        let pre1 = preTool("call_1", "git clone repo-X")
        let pre2 = preTool("call_2", "git clone repo-X")
        let perm1 = permission(frameID: "frame-1", command: "git clone repo-X")
        let perm2 = permission(frameID: "frame-2", command: "git clone repo-X")

        let out = binder.apply([pre1, pre2, perm1, perm2])
        #expect(requestKeys(in: out) == ["call_1", "call_2"])
    }

    // MARK: - Auto-approved tools do not capture later Permissions

    @Test
    func endedToolDoesNotCaptureLaterPermission() {
        var binder = HookToolPermissionBinder()
        let pre = preTool("call_A", "ls")
        let ended = toolEnded("call_A")

        _ = binder.apply([pre, ended])
        let out = binder.apply([permission(frameID: "frame-A", command: "ls")])

        // The PreToolUse was already consumed by PostToolUse (the tool ran to completion without asking for approval) → must not be bound wrongly.
        #expect(requestKeys(in: out) == [HookToolPermissionBinder.unboundRequestKey(frameID: "frame-A")])
    }

    // MARK: - Question (no stable operation identity → toolName FIFO)

    @Test
    func questionBindsByToolNameFifo() {
        var binder = HookToolPermissionBinder()
        let preQ1 = tool(
            "call_Q1",
            operation: .tool(name: "AskUserQuestion", inputSummary: "which?")
        )
        let preQ2 = tool(
            "call_Q2",
            operation: .tool(name: "AskUserQuestion", inputSummary: "which?")
        )
        let q1 = question(frameID: "frame-Q1")
        let q2 = question(frameID: "frame-Q2")

        let out = binder.apply([preQ1, preQ2, q1, q2])
        #expect(requestKeys(in: out) == ["call_Q1", "call_Q2"])
    }

    // MARK: - Non-unbound requests are not rewritten (rollout etc. carry their own id)

    @Test
    func realKeyedRequestIsLeftUntouched() {
        var binder = HookToolPermissionBinder()
        let request = UserInputRequestObservation.approval(
            ApprovalRequestObservation(
                toolActivityKey: "call_A",
                responseCapability: .sourceOnly,
                prompt: ApprovalPrompt(operation: .shell(command: "ls"))
            )
        )
        let observation = AgentObservation(
            sessionID: SessionID(product: .codex, productSessionID: "session-1"),
            occurredAt: .now, observedAt: .now,
            evidence: .directEvent,
            payload: .activity(
                turnKey: "turn-1",
                observation: .userInput(UserInputActivityObservation(
                    requestKey: "call_A", kind: .approval,
                    update: .requested(request)
                ))
            )
        )

        let out = binder.apply([observation])
        #expect(requestKeys(in: out) == ["call_A"])

        // plan approval with a real message_id likewise early-returns: neither anchor nor requestKey
        // is rewritten (Codex's assistantMessage anchor carries the real id).
        let planRequest = UserInputRequestObservation.planApproval(
            PlanApprovalRequestObservation(
                anchor: .assistantMessage(key: "msg_01"),
                responseCapability: .sourceOnly,
                responseOptions: [],
                prompt: PlanApprovalPrompt(plan: "# plan")
            )
        )
        let planObservation = AgentObservation(
            sessionID: SessionID(product: .codex, productSessionID: "codex-plan-session"),
            occurredAt: .now, observedAt: .now,
            evidence: .persistedRecord,
            payload: .activity(
                turnKey: "turn-1",
                observation: .userInput(UserInputActivityObservation(
                    requestKey: "msg_01", kind: .planApproval,
                    update: .requested(planRequest)
                ))
            )
        )

        let planOut = binder.apply([planObservation])
        let first = try! #require(planOut.first)
        guard case .activity(_, .userInput(let planUI)) = first.payload,
              case .requested(.planApproval(let plan)) = planUI.update else {
            Issue.record("expected plan approval observation")
            return
        }
        #expect(plan.anchor == .assistantMessage(key: "msg_01"))
        #expect(planUI.requestKey == "msg_01")
    }

    // MARK: - Helpers

    private func observation(
        sessionID: String = "session-1",
        turnKey: String = "turn-1",
        payload: TurnActivityObservation
    ) -> AgentObservation {
        AgentObservation(
            sessionID: SessionID(product: .codex, productSessionID: sessionID),
            occurredAt: .now, observedAt: .now,
            evidence: .directEvent,
            payload: .activity(turnKey: turnKey, observation: payload)
        )
    }

    private func preTool(_ key: String, _ command: String) -> AgentObservation {
        tool(key, operation: .shell(command: command))
    }

    private func tool(_ key: String, operation: AgentOperation) -> AgentObservation {
        observation(payload: .tool(ToolActivityObservation(
            activityKey: key,
            update: .started(operation: operation)
        )))
    }

    private func toolEnded(_ key: String) -> AgentObservation {
        observation(payload: .tool(ToolActivityObservation(
            activityKey: key,
            update: .ended
        )))
    }

    private func permission(
        frameID: String,
        command: String,
        capability: UserInputResponseCapability = .writeBack
    ) -> AgentObservation {
        let requestKey = HookToolPermissionBinder.unboundRequestKey(frameID: frameID)
        let request = UserInputRequestObservation.approval(
            ApprovalRequestObservation(
                toolActivityKey: requestKey,
                responseCapability: capability,
                prompt: ApprovalPrompt(operation: .shell(command: command))
            )
        )
        return observation(payload: .userInput(UserInputActivityObservation(
            requestKey: requestKey, kind: .approval,
            update: .requested(request)
        )))
    }

    private func question(frameID: String) -> AgentObservation {
        let requestKey = HookToolPermissionBinder.unboundRequestKey(frameID: frameID)
        let request = UserInputRequestObservation.question(
            QuestionRequestObservation(
                anchor: .toolActivity(key: requestKey),
                responseCapability: .writeBack,
                prompt: QuestionPromptObservation(questions: [
                    QuestionItemObservation(
                        questionKey: "q1",
                        text: "which option?",
                        answerMode: .freeText
                    )
                ])
            )
        )
        return observation(payload: .userInput(UserInputActivityObservation(
            requestKey: requestKey, kind: .question,
            update: .requested(request)
        )))
    }

    private func requestKeys(in observations: [AgentObservation]) -> [String] {
        observations.compactMap { observation in
            guard case .activity(_, .userInput(let ui)) = observation.payload else {
                return nil
            }
            return ui.requestKey
        }
    }
}
