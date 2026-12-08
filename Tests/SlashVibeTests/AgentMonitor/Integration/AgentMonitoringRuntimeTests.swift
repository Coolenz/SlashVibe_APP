import Foundation
import SlashVibeApplication
import SlashVibeDomain
import Testing
@testable import SlashVibeApp

/// The monitoring runtime as the product assembles it (`AgentMonitoringRuntime`), with the hook lane live: what a suspend does to
/// Agent Monitoring and what the resume after it brings back, as the agent and the outside world see it. This is the suspend and
/// resume the launch gate runs while the onboarding guide is run again (docs/pitfalls/suspend-resume-silent-death.md).
///
/// Entry: the runtime's lifecycle verbs and the hook stdin Claude Code hands to its hook command (`HookLaneScenario`).
/// Exit: the socket the agent's hooks connect to, the JSON the relay prints for the agent, the published snapshot, and the
/// completion notifications the outside world receives.
@Suite
@MainActor
struct AgentMonitoringRuntimeTests {

    @Test(.bug(id: "sign-out-leaves-a-question-answerable-without-a-route",
               "After the runtime is suspended and resumed a question keeps its answer control, and answering it fails: the handler that revoked its route stopped on the lane's generation change, before it reported the revocation"))
    func afterSuspendAndResumeTheLaneCarriesTheAgentsEventsAndTheUsersAnswersAgain() async throws {
        let scenario = try await HookLaneScenario.start(jumpPort: RecordingJumpExecutor())
        let coordinator = scenario.lane.coordinator
        let sessionID = HookLaneScenario.sessionID
        try await withTeardown({ await scenario.stop() }) {
            // Claude submits a prompt and a tool starts; then it asks, and this hook blocks until the answer comes back.
            try await scenario.openTurnAndStartTool(promptLine: 30, toolLine: 31)
            let askingRelay = try await scenario.blockingRelay(line: 32, event: "PermissionRequest")
            let asked = await eventuallyHolds("the question is on the card and can be answered") {
                await Self.question(on: coordinator, sessionID: sessionID)?.responseCapability == .writeBack
            }
            if !asked {
                let report = await scenario.cardReport()
                Issue.record(Comment(rawValue: report))
            }
            try #require(asked)

            // The gate suspends the runtime, as it does while the onboarding guide is run again.
            await scenario.runtime.suspend()

            // The lane is closed to the agent: a hook that arrives now has no socket to connect to, ...
            #expect(!FileManager.default.fileExists(atPath: scenario.claudeSocket.path))
            // ... and the hook that waited for an answer is let go with none, so the agent is not left waiting on an app that has stopped monitoring it.
            let released = try await askingRelay.finish()
            #expect(released.exitStatus == 0, "relay stderr: \(String(decoding: released.stderr, as: UTF8.self))")
            #expect(released.stdout.isEmpty)
            // The question stays on the card, and can no longer be answered from there.
            let afterSuspend = await Self.question(on: coordinator, sessionID: sessionID)
            #expect(afterSuspend?.responseCapability == .sourceOnly)

            // The guide completes: the gate starts the runtime again, and the lane is open to the agent as before.
            try await scenario.resume()

            // The agent's hooks reach the lane again, and the user's answer reaches the agent again: Claude submits a prompt, a tool
            // starts and asks permission, ...
            try await scenario.openTurnAndStartTool(promptLine: 11, toolLine: 12)
            let permissionRelay = try await scenario.blockingRelay(line: 13, event: "PermissionRequest")
            let requested = await eventuallyHolds("the permission request is on the card and can be answered") {
                await Self.approval(on: coordinator, sessionID: sessionID)?.responseCapability == .writeBack
            }
            if !requested {
                let report = await scenario.cardReport()
                Issue.record(Comment(rawValue: report))
            }
            try #require(requested)
            // ... the user approves, and the agent reads the decision.
            let approval = try #require(await Self.approval(on: coordinator, sessionID: sessionID))
            try await coordinator.submit(ApprovalSubmission(request: approval, decision: .approve))
            let decision = try await permissionRelay.finish()
            #expect(decision.exitStatus == 0, "relay stderr: \(String(decoding: decision.stderr, as: UTF8.self))")
            #expect((decision.hookSpecificOutput?["decision"] as? [String: Any])?["behavior"] as? String == "allow")

            // The tool ends, the turn completes, and the outside world hears of it.
            try await scenario.observe(line: 14, event: "PostToolUse")
            try await scenario.observe(line: 15, event: "Stop")
            let notified = await eventuallyHolds("the completed turn reaches the completion port") {
                await scenario.hasNotifiedCompletedTurn(of: sessionID)
            }
            try #require(notified)

            // Process exit: the runtime shuts down, and a reader of the lane's snapshots is let go. What was published before is
            // delivered first; the stream ends after it.
            let snapshots = Arrivals(await coordinator.makeSnapshotStream())
            let reading = await eventuallyHolds("the reader has the lane's latest snapshot") { !snapshots.values.isEmpty }
            try #require(reading)
            await scenario.stop()
            // Exit drains what the sources still hold before it ends the stream, and that takes longer under a full run's load.
            let ended = await eventuallyHolds("the lane's snapshot stream ends on exit", timeout: .seconds(10)) { snapshots.isEnded }
            try #require(ended)
        }
    }

    // MARK: - Helpers

    /// The question waiting on the session's card.
    private static func question(
        on coordinator: AgentMonitorCoordinator, sessionID: SessionID
    ) async -> QuestionRequest? {
        await coordinator.latestSnapshot()?.presences[sessionID]?.inputInbox.pendingQuestions.first
    }

    /// The permission request waiting on the session's card.
    private static func approval(
        on coordinator: AgentMonitorCoordinator, sessionID: SessionID
    ) async -> ApprovalRequest? {
        await coordinator.latestSnapshot()?.presences[sessionID]?.inputInbox.pendingApprovals.first
    }
}
