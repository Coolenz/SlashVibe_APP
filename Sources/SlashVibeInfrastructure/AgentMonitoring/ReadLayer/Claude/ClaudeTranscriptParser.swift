import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Claude Code transcript (`~/.claude/projects/<munged-cwd>/<session-uuid>.jsonl`)
/// Stateless parser from a single line → `AgentObservation` (persisted integration, Claude-side parser).
///
/// The transcript is the on-disk truth: hooks exist only when SlashVibe is installed and the app is running, while the transcript
/// is already written to disk when the session happens. Coverage:
/// - human `user` + `promptId` → turn start (turnKey = promptId).
/// - `assistant.message.content[].tool_use` → tool / question start.
/// - `user.message.content[].tool_result` → tool end; `toolUseResult.answers`
///   also proves that AskUserQuestion has been answered on the source side.
/// - Missing origin is let through: `/compact` and context-compression injection likewise have no origin but are real new turns;
///   those with origin and kind != human (peer / task-notification) are skipped.
/// - `ai-title` / `custom-title` → session title update (fields are camelCase `aiTitle` /
///   `customTitle`; written asynchronously by Claude, often missing at discovery, completed by ingress via reverse location).
///
/// **Turn terminal state is self-sufficient from the transcript** (isomorphic to Codex rollout's task_complete / turn_aborted):
/// - `assistant.message.stop_reason == "end_turn"` → turn `.completed` (carried by both the thinking /
///   text lines, with the reducer idempotent on terminal state; interrupted turns lack this field). The text is taken from the first text block of that line.
/// - Interrupt line (`[Request interrupted by user…]`, promptId = the interrupted turn) → `.aborted` —
///   the Claude transcript has no structured abort event (verified by exhaustively enumerating type/subtype), and this is the only interrupt record.
public enum ClaudeTranscriptParser {

    /// Single-line parse output. Meta updates are merged by ingress into the tracked state before synthesizing the descriptor.
    public struct Output: Sendable, Equatable {
        public var observations: [AgentObservation] = []
        public var titleUpdate: String?
        public var cwdUpdate: String?
        public var turnKeyUpdate: String?

        public init() {}
    }

    /// Parse one line. Assistant lines carry no promptId, and are attributed using the currentTurnKey maintained by ingress.
    public static func parse(
        line: String,
        sessionID: SessionID,
        observedAt: Date,
        currentTurnKey: String? = nil
    ) -> Output {
        var output = Output()
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return output
        }

        // The timestamp of a real transcript carries milliseconds (e.g. `2026-07-31T08:28:54.487Z`);
        // `ISO8601DateFormatter` does not parse fractional seconds by default, which would silently degrade occurredAt
        // to observedAt (the poll tick time). Use the same `.iso8601` strategy as CodexRolloutParser
        // (parses milliseconds and avoids one ICU formatter allocation per line).
        let occurredAt = (object["timestamp"] as? String)
            .flatMap { try? Date($0, strategy: .iso8601) } ?? observedAt

        switch object["type"] as? String {
        case "user":
            parseUser(
                object,
                sessionID: sessionID,
                occurredAt: occurredAt,
                observedAt: observedAt,
                currentTurnKey: currentTurnKey,
                into: &output
            )
        case "assistant":
            parseAssistant(
                object,
                sessionID: sessionID,
                occurredAt: occurredAt,
                observedAt: observedAt,
                currentTurnKey: currentTurnKey,
                into: &output
            )
        case "ai-title":
            // The field is camelCase `aiTitle` (reading the `title` key always gives an empty title).
            if let title = object["aiTitle"] as? String, !title.isEmpty {
                output.titleUpdate = title
            }
        case "custom-title":
            // Manual user rename: `customTitle`, which semantically should override ai-title.
            if let title = object["customTitle"] as? String, !title.isEmpty {
                output.titleUpdate = title
            }
        default:
            break
        }
        // cwd appears on the vast majority of business lines, so collect it uniformly.
        if let cwd = object["cwd"] as? String, !cwd.isEmpty {
            output.cwdUpdate = cwd
        }
        return output
    }

    // MARK: - user line

    private static func parseUser(
        _ object: [String: Any],
        sessionID: SessionID,
        occurredAt: Date,
        observedAt: Date,
        currentTurnKey: String?,
        into output: inout Output
    ) {
        guard object["isSidechain"] as? Bool != true else { return }
        if let resultBlocks = toolResultBlocks(object["message"]), !resultBlocks.isEmpty {
            parseToolResults(
                resultBlocks,
                object: object,
                sessionID: sessionID,
                occurredAt: occurredAt,
                observedAt: observedAt,
                currentTurnKey: currentTurnKey,
                into: &output
            )
            return
        }
        guard let promptID = object["promptId"] as? String, !promptID.isEmpty else { return }
        // Missing origin is let through (/compact and compression injection have no origin but are real new turns);
        // non-human lines with origin (peer / task-notification) are not user turns.
        if let origin = object["origin"] as? [String: Any], origin["kind"] as? String != "human" {
            return
        }
        let promptText = sanitizedPromptText(object["message"])
        // Interrupt line: Claude records the Esc abort as a fixed-text user line (promptId = the interrupted turn,
        // verified `[Request interrupted by user for tool use]` / `[Request interrupted by user]`).
        // Isomorphic to Codex `turn_aborted` → `.aborted(currentTurnKey)`, and creates no new turn.
        if promptText?.hasPrefix("[Request interrupted by user") == true {
            guard let turnKey = currentTurnKey else { return }
            output.observations.append(AgentObservation(
                sessionID: sessionID,
                occurredAt: occurredAt,
                observedAt: observedAt,
                evidence: .persistedRecord,
                payload: .turn(turnKey: turnKey, parentTurnKey: nil,
                               observation: .aborted(TurnCompletionObservation(text: nil)))
            ))
            return
        }
        let start = TurnStartObservation(taskPrompt: promptText)
        output.turnKeyUpdate = promptID
        output.observations.append(AgentObservation(
            sessionID: sessionID,
            occurredAt: occurredAt,
            observedAt: observedAt,
            evidence: .persistedRecord,
            payload: .turn(turnKey: promptID, parentTurnKey: nil, observation: .started(start))
        ))
    }

    // MARK: - tool lifecycle

    private static func parseAssistant(
        _ object: [String: Any],
        sessionID: SessionID,
        occurredAt: Date,
        observedAt: Date,
        currentTurnKey: String?,
        into output: inout Output
    ) {
        guard object["isSidechain"] as? Bool != true,
              let turnKey = currentTurnKey else {
            return
        }
        // Turn completion signal: `message.stop_reason == "end_turn"` (carried by both the thinking / text lines,
        // with the reducer idempotent on terminal state; interrupted turns lack this field, so no misjudgment). Emit only when the line carries a text block
        // — thinking comes first and text later, avoiding the thinking line landing completed(text: nil) first
        // and then the text line being dropped by terminal idempotency, losing the reply text.
        if let message = object["message"] as? [String: Any],
           message["stop_reason"] as? String == "end_turn",
           let text = assistantReplyText(message) {
            output.observations.append(AgentObservation(
                sessionID: sessionID,
                occurredAt: occurredAt,
                observedAt: observedAt,
                evidence: .persistedRecord,
                payload: .turn(turnKey: turnKey, parentTurnKey: nil,
                               observation: .completed(TurnCompletionObservation(text: text)))
            ))
        }
        guard let blocks = messageBlocks(object["message"]) else { return }
        for block in blocks where block["type"] as? String == "tool_use" {
            guard let activityKey = nonEmpty(block["id"] as? String),
                  let toolName = nonEmpty(block["name"] as? String),
                  let toolInput = hookJSON(block["input"]),
                  let operation = ClaudeToolOperation.operation(
                    toolName: toolName,
                    toolInput: toolInput
                  ) else {
                continue
            }
            output.observations.append(makeActivity(
                sessionID: sessionID,
                turnKey: turnKey,
                occurredAt: occurredAt,
                observedAt: observedAt,
                observation: .tool(ToolActivityObservation(
                    activityKey: activityKey,
                    update: .started(operation: operation)
                ))
            ))

            if toolName == "AskUserQuestion",
               let prompt = ClaudeQuestionPrompt.prompt(from: toolInput) {
                let request = UserInputRequestObservation.question(
                    QuestionRequestObservation(
                        anchor: .toolActivity(key: activityKey),
                        responseCapability: .sourceOnly,
                        prompt: prompt
                    )
                )
                output.observations.append(makeActivity(
                    sessionID: sessionID,
                    turnKey: turnKey,
                    occurredAt: occurredAt,
                    observedAt: observedAt,
                    observation: .userInput(UserInputActivityObservation(
                        requestKey: activityKey,
                        kind: .question,
                        update: .requested(request)
                    ))
                ))
            }
        }
    }

    private static func parseToolResults(
        _ blocks: [[String: Any]],
        object: [String: Any],
        sessionID: SessionID,
        occurredAt: Date,
        observedAt: Date,
        currentTurnKey: String?,
        into output: inout Output
    ) {
        guard let turnKey = nonEmpty(object["promptId"] as? String) ?? currentTurnKey else {
            return
        }
        let hasQuestionAnswers = ((object["toolUseResult"] as? [String: Any])?["answers"]
            as? [String: Any]) != nil

        for block in blocks {
            guard let activityKey = nonEmpty(block["tool_use_id"] as? String) else { continue }
            let update: ToolActivityUpdate
            if block["is_error"] as? Bool == true {
                update = .failed(text: ClaudeObservationAdapter.sanitized(block["content"] as? String))
            } else {
                update = .ended
            }
            output.observations.append(makeActivity(
                sessionID: sessionID,
                turnKey: turnKey,
                occurredAt: occurredAt,
                observedAt: observedAt,
                observation: .tool(ToolActivityObservation(
                    activityKey: activityKey,
                    update: update
                ))
            ))

            if hasQuestionAnswers {
                output.observations.append(makeActivity(
                    sessionID: sessionID,
                    turnKey: turnKey,
                    occurredAt: occurredAt,
                    observedAt: observedAt,
                    observation: .userInput(UserInputActivityObservation(
                        requestKey: activityKey,
                        kind: .question,
                        update: .resolved(.questionAnswered)
                    ))
                ))
            }
        }
    }

    /// `message.content` may be a plain string or an array of content blocks (take the first text block).
    private static func sanitizedPromptText(_ message: Any?) -> String? {
        guard let message = message as? [String: Any] else { return nil }
        let raw: String?
        if let text = message["content"] as? String {
            raw = text
        } else if let blocks = message["content"] as? [[String: Any]] {
            raw = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String
        } else {
            raw = nil
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        // A truncation cap of the same magnitude as the hook side, avoiding over-long prompts entering the Domain.
        return String(trimmed.prefix(1_200))
    }

    /// Assistant line reply text: the content array takes the first text block (the string degenerate form is also supported).
    /// The truncation cap matches `sanitizedPromptText` / the hook-side `sanitized` (1_200).
    private static func assistantReplyText(_ message: [String: Any]) -> String? {
        let raw: String?
        if let text = message["content"] as? String {
            raw = text
        } else if let blocks = message["content"] as? [[String: Any]] {
            raw = blocks.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String
        } else {
            raw = nil
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return String(trimmed.prefix(1_200))
    }

    private static func messageBlocks(_ message: Any?) -> [[String: Any]]? {
        (message as? [String: Any])?["content"] as? [[String: Any]]
    }

    private static func toolResultBlocks(_ message: Any?) -> [[String: Any]]? {
        messageBlocks(message)?.filter { $0["type"] as? String == "tool_result" }
    }

    private static func hookJSON(_ value: Any?) -> HookJSON? {
        guard let value,
              JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value),
              let decoded = try? JSONDecoder().decode(HookJSON.self, from: data) else {
            return nil
        }
        return decoded
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func makeActivity(
        sessionID: SessionID,
        turnKey: String,
        occurredAt: Date,
        observedAt: Date,
        observation: TurnActivityObservation
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: occurredAt,
            observedAt: observedAt,
            evidence: .persistedRecord,
            payload: .activity(turnKey: turnKey, observation: observation)
        )
    }
}
