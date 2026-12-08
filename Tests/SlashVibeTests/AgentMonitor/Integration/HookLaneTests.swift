import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeApp

/// The live hook lane as the product assembles it (`AgentMonitorComposition.make`), started by the monitoring runtime
/// and driven by the packaged relay and a real capture of Claude Code's hooks
/// (`lab/agent-monitoring/fixtures/replay/claude/hook/`).
///
/// Entry: the hook stdin Claude Code hands to its hook command. Exit: the published snapshot, the JSON the relay prints
/// for the agent, and the completion notification the outside world receives.
@Suite(.serialized)
@MainActor
struct HookLaneTests {

    @Test
    func aQuestionIsAnsweredBackThroughTheRelayAndTheTurnCompletes() async throws {
        let scenario = try await HookLaneScenario.start(jumpPort: RecordingJumpExecutor())
        try await withTeardown({ await scenario.stop() }) {
            let coordinator = scenario.lane.coordinator
            let sessionID = HookLaneScenario.sessionID

            // The prompt opens the turn and the tool starts.
            try await scenario.openTurnAndStartTool(promptLine: 30, toolLine: 31)

            // Claude asks; this hook blocks until the answer comes back.
            let askingRelay = try await scenario.blockingRelay(line: 32, event: "PermissionRequest")
            let shown = await eventuallyHolds("the question is pending on the card") {
                await coordinator.latestSnapshot()?.presences[sessionID]?.inputInbox.pendingQuestions.isEmpty == false
            }
            if !shown {
                let report = await scenario.cardReport()
                Issue.record(Comment(rawValue: report))
            }
            try #require(shown)

            // The user answers on the card.
            let request = try #require(
                await coordinator.latestSnapshot()?.presences[sessionID]?.inputInbox.pendingQuestions.first)
            #expect(request.responseCapability == .writeBack)
            let item = try #require(request.prompt.questions.first)
            let beta = try #require(option(in: item, labelled: "Beta"))
            try await coordinator.submit(try QuestionSubmission(
                request: request,
                answers: [try QuestionAnswer(question: item, value: .singleChoice(optionID: beta.id, freeformText: nil))]))

            // What the agent reads: its own tool input, with the answer merged in.
            let answer = try await askingRelay.finish()
            #expect(answer.exitStatus == 0, "relay stderr: \(String(decoding: answer.stderr, as: UTF8.self))")
            let updatedInput = try #require(answer.updatedToolInput)
            #expect(updatedInput["answers"] as? [String: String] == [HookLaneScenario.questionText: "Beta"])
            #expect((updatedInput["questions"] as? [Any])?.count == 1)

            // The answered question leaves the card.
            let closed = await eventuallyHolds("the answered question leaves the card") {
                await coordinator.latestSnapshot()?.presences[sessionID]?.inputInbox.pendingQuestions.isEmpty == true
            }
            try #require(closed)

            // The tool ends and the turn completes.
            try await scenario.observe(line: 33, event: "PostToolUse")
            try await scenario.observe(line: 34, event: "Stop")

            // The turn's end reaches the outside world as one completion notification.
            let notified = await eventuallyHolds("the completed turn reaches the completion port") {
                await scenario.hasNotifiedCompletedTurn(of: sessionID)
            }
            try #require(notified)
        }
    }

    // MARK: - Helpers

    private func option(in item: QuestionItem, labelled label: String) -> QuestionOption? {
        guard case .singleChoice(let options) = item.answerMode else { return nil }
        return options.first { $0.label == label }
    }
}
