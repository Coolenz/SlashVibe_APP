import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing
@testable import SlashVibeApp

/// The Claude data plane under the monitoring runtime's lifecycle: what a suspend stops and what the resume after it picks up, as the
/// agent writes its transcript and the outside world reads the card. In the product the launch gate suspends the runtime while the
/// onboarding guide is run again, and starts it when the guide completes.
///
/// Entry: the runtime's lifecycle verbs, and the transcript as Claude Code appends to it (`ClaudeDataPlaneScenario`).
/// Exit: the published snapshot, and the completion notifications the outside world receives.
@Suite
@MainActor
struct ClaudeDataPlaneTests {

    @Test
    func afterSuspendAndResumeTheCardShowsTheReplyTheAgentWroteMeanwhile() async throws {
        let scenario = try await ClaudeDataPlaneScenario.start()
        let sessionID = ClaudeDataPlaneScenario.sessionID
        let reply = ClaudeDataPlaneScenario.reply
        try await withTeardown({ await scenario.stop() }) {
            // The engine's beats bring the transcript in and probe the process, and the card shows the capture's turn at work. The
            // first beats fall three seconds after the start, later under a full run's load.
            let atWork = await eventuallyHolds(
                "the card shows the captured session's turn at work", timeout: .seconds(20)
            ) {
                guard case .working = await scenario.mainTurn()?.state else { return false }
                return true
            }
            if !atWork {
                let report = await scenario.lane.cardReport()
                Issue.record(Comment(rawValue: report))
            }
            try #require(atWork)

            // The gate suspends the runtime. The agent finishes the turn meanwhile.
            await scenario.runtime.suspend()
            try scenario.agentWritesTheReply()

            // The gate starts the runtime again, and the plane takes up the transcript where it stopped reading.
            try await scenario.resume()

            // The turn completes on the card with the reply the agent wrote, and the outside world hears of it.
            let completed = await eventuallyHolds(
                "the card shows the turn completed with the reply the agent wrote while the runtime was suspended",
                timeout: .seconds(20)
            ) {
                guard case .completed(let completion) = await scenario.mainTurn()?.state else { return false }
                return completion.text == reply
            }
            if !completed {
                let report = await scenario.lane.cardReport()
                Issue.record(Comment(rawValue: report))
            }
            try #require(completed)
            let notified = await eventuallyHolds("the completed turn reaches the completion port") {
                await scenario.lane.hasNotifiedCompletedTurn(of: sessionID)
            }
            try #require(notified)
        }
    }
}
