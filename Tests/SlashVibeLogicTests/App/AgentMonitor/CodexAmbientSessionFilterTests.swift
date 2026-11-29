import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// The Codex app's ambient suggestion (daily recommendation) background session does not write a rollout,
/// and its hook frames do not carry `transcript_path` either (all events of a real session always carry it, see
/// in-loop capture and cross-validation with third-party bridge logs).
/// The adapter ignores such frames as a whole (empty list, not rejection), to avoid a never-ending ghost card appearing on the island.
@Suite struct CodexAmbientSessionFilterTests {

    private let baseDate = Date(timeIntervalSince1970: 1_783_000_000)
    private let ambientSessionID = "019fcac9-6f45-74f2-986f-f4277c980238"

    @Test(arguments: ["SessionStart", "UserPromptSubmit", "PostToolUse"])
    func frameWithoutTranscriptIsIgnored(hookEvent: String) {
        let payload: String
        switch hookEvent {
        case "SessionStart":
            payload = """
            {"session_id":"\(ambientSessionID)","hook_event_name":"SessionStart","cwd":"/Users/me"}
            """
        case "UserPromptSubmit":
            payload = """
            {"session_id":"\(ambientSessionID)","hook_event_name":"UserPromptSubmit","turn_id":"turn-1","cwd":"/Users/me","prompt":"# Overview Generate 0 to 3 hyperpersonalized suggestions"}
            """
        default:
            payload = """
            {"session_id":"\(ambientSessionID)","hook_event_name":"PostToolUse","turn_id":"turn-1","tool_name":"Bash","tool_use_id":"call_01","cwd":"/Users/me"}
            """
        }

        #expect(adapted(payload: payload).isEmpty)
    }

    @Test
    func sessionStartWithTranscriptProducesSession() {
        let observations = adapted(payload: """
        {"session_id":"019fcaca-0990-7ae3-960e-1c338c1888ca","hook_event_name":"SessionStart","cwd":"/Users/me/Projects/sub2api","transcript_path":"/Users/me/.codex/sessions/2026/08/04/rollout-2026-08-04T11-21-06-019fcaca-0990-7ae3-960e-1c338c1888ca.jsonl"}
        """)

        #expect(!observations.isEmpty)
        guard case .session(let session) = observations.first?.payload else {
            Issue.record("expected session observation")
            return
        }
        guard case .started = session else {
            Issue.record("expected .started, got \(session)")
            return
        }
    }

    // MARK: - Helpers

    private func adapted(payload: String) -> [AgentObservation] {
        let context = HookInvocationContext(
            bundleIdentifier: "com.openai.codex",
            capturedAt: baseDate,
            cwd: nil,
            parentPid: nil,
            termProgram: nil,
            termSessionId: nil,
            tmuxPane: nil,
            tty: nil
        )
        let result = CodexObservationAdapter.observations(
            frameID: "ambient-filter-test",
            payload: Data(payload.utf8),
            context: context,
            deliveryMode: .fireAndForget,
            observedAt: context.capturedAt
        )
        switch result {
        case .success(let observations):
            return observations
        case .failure(let rejection):
            Issue.record("adapter rejected frame: \(rejection)")
            return []
        }
    }
}
