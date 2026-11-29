import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Regression tests for `CodexRolloutParser` parsing the `item_completed` envelope of Codex CLI ≥ 0.149.
///
/// Since 0.149 the rollout `event_msg` uses `item_completed` + typed items in place of
/// `user_message` / `agent_message` (same shape for official and third-party relays). Covers:
/// - `UserMessage` → `taskStarted(taskPrompt:)`.
/// - Tool-family items (`CommandExecution` / `McpToolCall` / `Extension`) → tool terminal state:
///   since 0.158 code-mode, model-level calls only describe a JS wrapper, and these entries (id = inner `exec-<uuid>`,
///   in the same namespace as hook `PreToolUse.tool_use_id`) are the only rollout carrier of a command's end;
///   completed → `.ended`, failed → `.failed`.
@Suite struct ItemCompletedCodexRolloutParserTests {

    private let session = CodexRolloutSessionMeta(
        threadID: "codex-item-thread", cwd: "/tmp", transcriptPath: "/tmp/t.jsonl")
    private let observedAt = Date(timeIntervalSince1970: 1_783_000_000)
    private let turnKey = "codex-item-turn"

    private func parse(_ line: String, currentTurnKey: String? = "codex-item-turn") -> [AgentObservation] {
        CodexRolloutParser.parse(
            line: line, session: session, observedAt: observedAt,
            currentTurnKey: currentTurnKey
        ).observations
    }

    private func eventLine(item: String) -> String {
        """
        {"type":"event_msg","timestamp":"2026-09-01T00:00:00Z","payload":{"type":"item_completed","item":\(item)}}
        """
    }

    private func startedPrompt(_ observations: [AgentObservation]) -> String? {
        guard case .turn(let turnKey, nil, .started(let start))? = observations.first?.payload else {
            return nil
        }
        #expect(turnKey == self.turnKey)
        return start.taskPrompt
    }

    private func progressText(_ observations: [AgentObservation]) -> String? {
        guard case .turn(let turnKey, nil, .progress(let progress))? = observations.first?.payload else {
            return nil
        }
        #expect(turnKey == self.turnKey)
        return progress.text
    }

    @Test
    func userMessageItemEmitsTurnStartWithTaskPrompt() {
        let line = eventLine(item: """
        {"type":"UserMessage","id":"01a05cc1-a093-75a0-9057-a44b2b41ce9c","client_id":"ea35dc40","content":[{"type":"text","text":"Help me look at this error\\n","text_elements":[]}]}
        """)

        let observations = parse(line)

        #expect(observations.count == 1)
        #expect(startedPrompt(observations) == "Help me look at this error")
    }

    // MARK: - Tool-family items (CommandExecution / FileChange / McpToolCall / Extension)

    private func toolUpdate(_ observations: [AgentObservation]) -> (String, String, ToolActivityUpdate)? {
        guard case .activity(let turnKey, .tool(let toolObs))? = observations.first?.payload else {
            return nil
        }
        return (turnKey, toolObs.activityKey, toolObs.update)
    }

    private func toolEventLine(item: String, turnID: String? = nil) -> String {
        let turnField = turnID.map { "\"turn_id\":\"\($0)\"," } ?? ""
        return """
        {"type":"event_msg","timestamp":"2026-09-01T00:00:00Z","payload":{"type":"item_completed",\(turnField)"item":\(item)}}
        """
    }

    @Test
    func commandExecutionCompletedItemEmitsToolEnded() {
        let line = toolEventLine(item: """
        {"type":"CommandExecution","id":"exec-98b7e2ab-bae6","status":"completed","command":["/bin/zsh","-lc","git status --short"],"exit_code":0}
        """)

        let observations = parse(line)

        #expect(observations.count == 1)
        let update = try! #require(toolUpdate(observations))
        #expect(update == (self.turnKey, "exec-98b7e2ab-bae6", .ended))
    }

    @Test
    func commandExecutionFailedItemEmitsToolFailed() {
        let line = toolEventLine(item: """
        {"type":"CommandExecution","id":"exec-50365f1e-7e4d","status":"failed","exit_code":64,"stderr":""}
        """)

        let update = try! #require(toolUpdate(parse(line)))
        #expect(update == (self.turnKey, "exec-50365f1e-7e4d", .failed(text: nil)))
    }

    @Test
    func mcpToolCallAndExtensionItemsEmitToolEnded() {
        let mcpLine = toolEventLine(item: """
        {"type":"McpToolCall","id":"exec-9b9b0d13-eb00","status":"completed","server":"demo"}
        """)
        let extensionLine = toolEventLine(item: """
        {"type":"Extension","kind":"web.search","id":"exec-bdfe587a-0001","query":"CGEventPost","results":[]}
        """)

        #expect(toolUpdate(parse(mcpLine))?.1 == "exec-9b9b0d13-eb00")
        #expect(toolUpdate(parse(extensionLine))?.1 == "exec-bdfe587a-0001")
    }

}
