import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Regression tests for `CodexRolloutParser`'s attribution of `task_complete` terminal states.
///
/// A payload carrying an `error` object (upstream `TurnCompleteEvent.error`, e.g. a security policy termination cyber_policy,
/// rate limiting, stream disconnect) must reduce to `.failed` — rollout does not persist a standalone transient error
/// event, and this field is the only carrier of the failure signal; missing it would misattribute a security-terminated turn as completed.
/// Isomorphic upstream rule: `thread_history_projection` maps `error.is_some → TurnStatus::Failed`.
@Suite struct CodexRolloutTurnOutcomeParserTests {

    private let session = CodexRolloutSessionMeta(
        threadID: "codex-outcome-thread", cwd: "/tmp", transcriptPath: "/tmp/t.jsonl")
    private let observedAt = Date(timeIntervalSince1970: 1_789_968_500)
    private let turnKey = "01a0c26f-eb09"

    private func parse(_ line: String, currentTurnKey: String? = "01a0c26f-eb09") -> [AgentObservation] {
        CodexRolloutParser.parse(
            line: line, session: session, observedAt: observedAt,
            currentTurnKey: currentTurnKey
        ).observations
    }

    private func turnOutcome(_ observations: [AgentObservation]) -> TurnObservation? {
        guard case .turn(let turnKey, nil, let observation)? = observations.first?.payload else {
            return nil
        }
        #expect(turnKey == self.turnKey)
        return observation
    }

    /// The `error` object of task_complete / turn_complete is the only carrier of the failure signal:
    /// error present → `.failed` (a blank message falls to nil); no error / null → `.completed`.
    @Test(arguments: TaskCompleteVariant.allCases)
    func taskCompleteErrorFieldDrivesTerminalOutcome(variant: TaskCompleteVariant) {
        let observations = parse(variant.line)
        #expect(observations.count == 1)
        guard case .turn(let parsedTurnKey, nil, let observation)? = observations.first?.payload else {
            Issue.record("expected turn observation, got \(String(describing: observations.first?.payload))")
            return
        }
        #expect(parsedTurnKey == turnKey)

        switch variant.expected {
        case .failed(let expectedText):
            guard case .failed(let completion) = observation else {
                Issue.record("expected .failed, got \(String(describing: observation))")
                return
            }
            #expect(completion.text == expectedText)
        case .completed(let expectedText):
            guard case .completed(let completion) = observation else {
                Issue.record("expected .completed, got \(String(describing: observation))")
                return
            }
            #expect(completion.text == expectedText)
        }
    }

    @Test
    func erroredTaskCompleteFallsBackToCurrentTurnKey() {
        // turn_aborted is isomorphic: an error terminal line that carries no turn_id lands on currentTurnKey.
        let line = """
        {"timestamp":"2026-09-21T05:28:35.764Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":null,"error":{"message":"flagged","codex_error_info":"misalignment_policy_violation"}}}
        """

        guard case .failed? = turnOutcome(parse(line)) else {
            Issue.record("expected .failed")
            return
        }
    }
}

/// task_complete terminal expectations: `.failed` / `.completed` each carry completion text (blank means nil).
enum OutcomeExpectation: Sendable {
    case failed(String?)
    case completed(String?)
}

/// Upstream wire shape matrix (error object / null / absent / aliased event) → terminal expectation.
enum TaskCompleteVariant: String, CaseIterable, Sendable {
    case error
    case noError
    case nullError
    case blankErrorMessage
    case turnCompleteAlias

    var line: String {
        switch self {
        case .error:
            // A sub2api safe-termination record (cyber_policy).
            return """
            {"timestamp":"2026-09-21T05:28:35.764Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"01a0c26f-eb09","last_agent_message":null,"error":{"message":"This content was flagged for possible cybersecurity risk. If this seems wrong, try rephrasing your request.","codex_error_info":"cyber_policy"},"started_at":1789968509,"completed_at":1789968515,"duration_ms":6052}}
            """
        case .noError:
            return """
            {"timestamp":"2026-09-21T04:50:48.463Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"01a0c26f-eb09","last_agent_message":"curl \u{7ED3}\u{679C}\u{5982}\u{4E0B}\u{3002}","started_at":1789968423,"completed_at":1789968443}}
            """
        case .nullError:
            // Option::None serializes to null: not a failure.
            return """
            {"timestamp":"2026-09-21T04:50:48.463Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"01a0c26f-eb09","last_agent_message":null,"error":null}}
            """
        case .blankErrorMessage:
            return """
            {"timestamp":"2026-09-21T05:28:35.764Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"01a0c26f-eb09","last_agent_message":null,"error":{"message":"  ","codex_error_info":"other"}}}
            """
        case .turnCompleteAlias:
            return """
            {"timestamp":"2026-09-21T05:28:35.764Z","type":"event_msg","payload":{"type":"turn_complete","turn_id":"01a0c26f-eb09","last_agent_message":null,"error":{"message":"stream disconnected","codex_error_info":"response_stream_disconnected"}}}
            """
        }
    }

    var expected: OutcomeExpectation {
        switch self {
        case .error:
            return .failed(
                "This content was flagged for possible cybersecurity risk. If this seems wrong, try rephrasing your request.")
        case .noError:
            return .completed("curl \u{7ED3}\u{679C}\u{5982}\u{4E0B}\u{3002}")
        case .nullError:
            return .completed(nil)
        case .blankErrorMessage:
            return .failed(nil)
        case .turnCompleteAlias:
            return .failed("stream disconnected")
        }
    }
}
