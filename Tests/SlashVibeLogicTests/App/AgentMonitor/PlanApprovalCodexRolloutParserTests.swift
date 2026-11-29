import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Plan approval parsing regression tests for `CodexRolloutParser`.
///
/// Covers:
/// - `response_item` `type=message` `role=assistant` containing `<proposed_plan>` →
///   message-anchored sourceOnly plan approval (no route, no options).
/// - developer / user templates containing `<proposed_plan>` are ignored (developer base_instructions
///   may contain example snippets and must not be misjudged).
/// - No `<proposed_plan>` / empty content / no currentTurnKey → no request is sent.
@Suite struct PlanApprovalCodexRolloutParserTests {

    private let session = CodexRolloutSessionMeta(
        threadID: "codex-plan-thread", cwd: "/tmp", transcriptPath: "/tmp/t.jsonl")
    private let observedAt = Date(timeIntervalSince1970: 1_783_000_000)
    private let turnKey = "codex-plan-turn"

    private func parse(_ line: String, currentTurnKey: String? = "codex-plan-turn") -> [AgentObservation] {
        CodexRolloutParser.parse(
            line: line, session: session, observedAt: observedAt,
            currentTurnKey: currentTurnKey
        ).observations
    }

    private func planApprovalRequest(_ observations: [AgentObservation]) -> PlanApprovalRequestObservation? {
        for observation in observations {
            guard case .activity(_, .userInput(let ui)) = observation.payload,
                  case .requested(.planApproval(let plan)) = ui.update else { continue }
            return plan
        }
        return nil
    }

    private func responseLine(role: String, id: String, text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        {"type":"response_item","timestamp":"2026-01-01T00:00:00Z","payload":{"type":"message","role":"\(role)","id":"\(id)","content":[{"type":"output_text","text":"\(escaped)"}]}}
        """
    }

    @Test
    func assistantMessageWithProposedPlanEmitsSourceOnlyPlanApproval() {
        let line = responseLine(
            role: "assistant", id: "msg_01",
            text: "<proposed_plan>\n# plan\n1. step\n</proposed_plan>"
        )

        let plan = try! #require(planApprovalRequest(parse(line)))

        #expect(plan.anchor == .assistantMessage(key: "msg_01"))
        #expect(plan.responseCapability == .sourceOnly)
        #expect(plan.responseOptions.isEmpty)
        #expect(plan.prompt.plan == "# plan\n1. step")
    }

    enum NoUsablePlan: Sendable, CaseIterable {
        case noProposedPlan
        case emptyProposedPlan
        case missingCurrentTurnKey
    }

    @Test(arguments: NoUsablePlan.allCases)
    func planApprovalIsNotEmittedWithoutUsablePlan(row: NoUsablePlan) {
        let line: String
        let currentTurnKey: String?
        switch row {
        case .noProposedPlan:
            line = responseLine(role: "assistant", id: "msg_02", text: "just chatting, no plan here")
            currentTurnKey = "codex-plan-turn"
        case .emptyProposedPlan:
            line = responseLine(role: "assistant", id: "msg_04", text: "<proposed_plan>\n   \n</proposed_plan>")
            currentTurnKey = "codex-plan-turn"
        case .missingCurrentTurnKey:
            line = responseLine(role: "assistant", id: "msg_03", text: "<proposed_plan>\n# plan\n</proposed_plan>")
            currentTurnKey = nil
        }

        #expect(planApprovalRequest(parse(line, currentTurnKey: currentTurnKey)) == nil)
    }

    @Test
    func developerMessageWithProposedPlanIsIgnored() {
        // developer base_instructions may contain <proposed_plan> example snippets — must not be misjudged.
        let line = responseLine(
            role: "developer", id: "dev_01",
            text: "<proposed_plan>\n# template plan\n</proposed_plan>"
        )

        #expect(planApprovalRequest(parse(line)) == nil)
    }
}
