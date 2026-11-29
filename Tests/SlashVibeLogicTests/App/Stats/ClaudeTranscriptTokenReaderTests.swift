import Foundation
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import Testing

/// Claude transcript line-signal extraction (per-line reader spec; cumulative semantics belong to
/// the `SessionTokenUsageTracker` tests).
@Suite struct ClaudeTranscriptTokenReaderTests {

    private let timestampISO = "2026-02-25T06:13:20.000Z"

    @Test
    func assistantLineYieldsUsageWithCacheFields() throws {
        let line = """
        {"type":"assistant","timestamp":"\(timestampISO)","message":{"role":"assistant","content":[{"type":"text","text":"Done"}],"usage":{"input_tokens":450,"output_tokens":50,"cache_creation_input_tokens":120,"cache_read_input_tokens":880}}}
        """
        let signal = ClaudeTranscriptTokenReader.signal(fromLine: line)
        let usage = try #require(signal?.assistantUsage)
        #expect(usage.inputTokens == 450)
        #expect(usage.outputTokens == 50)
        #expect(usage.cacheCreationTokens == 120)
        #expect(usage.cacheReadTokens == 880)
        // The two cache items count toward the total (billing basis).
        #expect(usage.totalTokens == 1_500)
        #expect(signal?.isHumanPrompt == false)
    }

    @Test
    func humanPromptJudgmentMirrorsTranscriptParser() {
        func promptLine(_ extra: String, content: String = "\"hello\"") -> String {
            """
            {"type":"user","promptId":"turn-1","timestamp":"\(timestampISO)","message":{"content":\(content)}\(extra),"cwd":"/tmp"}
            """
        }
        let human = promptLine(",\"origin\":{\"kind\":\"human\"}")
        let originAbsent = promptLine("")
        let toolResult = promptLine(
            ",\"origin\":{\"kind\":\"human\"}",
            content: "[{\"type\":\"tool_result\",\"tool_use_id\":\"t1\",\"content\":\"ok\"}]"
        )
        let interrupted = promptLine(
            ",\"origin\":{\"kind\":\"human\"}",
            content: "\"[Request interrupted by user for tool use]\""
        )
        let sidechain = "{\"type\":\"user\",\"isSidechain\":true,\"promptId\":\"turn-1\",\"timestamp\":\"\(timestampISO)\",\"message\":{\"content\":\"subagent\"},\"origin\":{\"kind\":\"human\"}}"
        let peerOrigin = promptLine(",\"origin\":{\"kind\":\"peer\"}")
        let noPromptID = "{\"type\":\"user\",\"timestamp\":\"\(timestampISO)\",\"message\":{\"content\":\"hello\"}}"

        // A line judged as a prompt carries isHumanPrompt = true; a user line judged as non-prompt
        // has no statistical value as a whole (no usage, no prompt count), and signal is nil.
        #expect(ClaudeTranscriptTokenReader.signal(fromLine: human)?.isHumanPrompt == true)
        #expect(ClaudeTranscriptTokenReader.signal(fromLine: originAbsent)?.isHumanPrompt == true)
        #expect(ClaudeTranscriptTokenReader.signal(fromLine: toolResult) == nil)
        #expect(ClaudeTranscriptTokenReader.signal(fromLine: interrupted) == nil)
        #expect(ClaudeTranscriptTokenReader.signal(fromLine: sidechain) == nil)
        #expect(ClaudeTranscriptTokenReader.signal(fromLine: peerOrigin) == nil)
        #expect(ClaudeTranscriptTokenReader.signal(fromLine: noPromptID) == nil)
    }

}
