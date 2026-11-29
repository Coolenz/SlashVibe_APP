import Foundation
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Codex rollout line signal extraction (line-by-line reader spec; cumulative semantics belong to the
/// `SessionTokenUsageTracker` tests).
@Suite struct CodexRolloutTokenReaderTests {

    private let timestampISO = "2026-02-25T06:13:20.000Z"

    @Test
    func tokenCountYieldsCumulativeUsage() throws {
        let line = """
        {"timestamp":"\(timestampISO)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":900,"output_tokens":100,"total_tokens":1000}}}}
        """
        let usage = try #require(CodexRolloutTokenReader.signal(fromLine: line)?.cumulativeUsage)
        #expect(usage.inputTokens == 900)
        #expect(usage.outputTokens == 100)
        #expect(usage.totalTokens == 1_000)

        // total_tokens omitted → fall back to input+output.
        let noExplicitTotal = """
        {"timestamp":"\(timestampISO)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":700,"output_tokens":50}}}}
        """
        let fallback = try #require(
            CodexRolloutTokenReader.signal(fromLine: noExplicitTotal)?.cumulativeUsage
        )
        #expect(fallback.totalTokens == 750)
    }

    @Test
    func userMessageItemCompletedYieldsPromptOnlyWithNonEmptyText() {
        // Unified envelope since Codex CLI 0.149: item_completed + typed item,
        // UserMessage entry text is in item.content[].text.
        let prompt = """
        {"timestamp":"\(timestampISO)","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"um-1","content":[{"type":"text","text":"\u{4ECA}\u{5929}\u{5929}\u{6C14}\u{5982}\u{4F55}\u{FF1F}","text_elements":[]}]}}}
        """
        let whitespaceOnly = """
        {"timestamp":"\(timestampISO)","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","id":"um-2","content":[{"type":"text","text":"  "}]}}}
        """
        let agentMessage = """
        {"timestamp":"\(timestampISO)","type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","id":"am-1","content":[{"type":"Text","text":"done"}]}}}
        """
        #expect(CodexRolloutTokenReader.signal(fromLine: prompt)?.isHumanPrompt == true)
        #expect(CodexRolloutTokenReader.signal(fromLine: prompt)?.cumulativeUsage == nil)
        // Whitespace-only text is not a prompt, the whole line has no statistical value → nil.
        #expect(CodexRolloutTokenReader.signal(fromLine: whitespaceOnly) == nil)
        // An AgentMessage entry is a model reply, not a user prompt.
        #expect(CodexRolloutTokenReader.signal(fromLine: agentMessage) == nil)
    }

}
