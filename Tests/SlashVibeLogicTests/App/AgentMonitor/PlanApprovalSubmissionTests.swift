import Foundation
import SlashVibeDomain
import Testing

/// Feedback validation of `PlanApprovalSubmission` (revise requires it, the others forbid it).
@Suite
struct PlanApprovalSubmissionTests {

    private func makeRequest(
        options: [PlanApprovalResponseOption]
    ) -> PlanApprovalRequest {
        let turnID = TurnID(
            sessionID: SessionID(product: .claudeCode, productSessionID: "session-1"),
            turnKey: "turn-1"
        )
        return PlanApprovalRequest(
            id: UserInputID(turnID: turnID, kind: .planApproval, requestKey: "toolu_01"),
            requestedAt: Date(timeIntervalSince1970: 0),
            anchor: .toolActivity(key: "toolu_01", toolName: "ExitPlanMode"),
            responseCapability: .writeBack,
            prompt: PlanApprovalPrompt(plan: "# plan"),
            responseOptions: options
        )
    }

    private let options: [PlanApprovalResponseOption] = [
        .init(key: "auto", title: "Auto mode"),
        .init(key: "revise", title: "Tell Claude what to change", allowsFeedback: true),
    ]

    @Test
    func reviseWithoutFeedbackThrowsFeedbackRequired() {
        #expect(throws: PlanApprovalSubmission.ValidationError.feedbackRequired) {
            _ = try PlanApprovalSubmission(request: makeRequest(options: options), responseOptionKey: "revise")
        }
    }

    enum HappySubmission: Sendable, CaseIterable {
        case reviseWithFeedback
        case plainOption
    }

    @Test(arguments: HappySubmission.allCases)
    func happySubmissionsTrimFeedbackAndKeepOption(row: HappySubmission) throws {
        switch row {
        case .reviseWithFeedback:
            let submission = try PlanApprovalSubmission(
                request: makeRequest(options: options),
                responseOptionKey: "revise",
                feedback: "  add tests  "
            )
            #expect(submission.responseOptionKey == "revise")
            #expect(submission.feedback == "add tests")
        case .plainOption:
            let submission = try PlanApprovalSubmission(
                request: makeRequest(options: options),
                responseOptionKey: "auto"
            )
            #expect(submission.feedback == nil)
        }
    }
}
