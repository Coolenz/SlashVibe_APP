import Foundation
import SlashVibeDomain

/// Token statistics signals of a single Claude transcript line (extracted line by line; accumulated state belongs to
/// `SessionTokenUsageTracker`, and the reader does not hold the full text).
public struct ClaudeTranscriptUsageSignal: Sendable, Equatable {
    /// Usage increment of an assistant line. cache_creation / cache_read are both counted — cache read
    /// accounts for the bulk in real sessions, and without it the numbers would not match billing.
    public struct AssistantUsage: Sendable, Equatable {
        public let inputTokens: Int
        public let outputTokens: Int
        public let cacheCreationTokens: Int
        public let cacheReadTokens: Int

        public var totalTokens: Int {
            inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
        }

        public init(
            inputTokens: Int,
            outputTokens: Int,
            cacheCreationTokens: Int,
            cacheReadTokens: Int
        ) {
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.cacheCreationTokens = cacheCreationTokens
            self.cacheReadTokens = cacheReadTokens
        }
    }

    public let assistantUsage: AssistantUsage?
    public let isHumanPrompt: Bool

    public init(assistantUsage: AssistantUsage?, isHumanPrompt: Bool) {
        self.assistantUsage = assistantUsage
        self.isHumanPrompt = isHumanPrompt
    }
}

/// Token statistics line signal extraction for Claude Code transcript JSONL (a pure-function facade).
public enum ClaudeTranscriptTokenReader {

    /// Parse one line into signals meaningful to token statistics; irrelevant lines return nil.
    public static func signal(fromLine line: String) -> ClaudeTranscriptUsageSignal? {
        guard let object = JSONLineParser.jsonObject(from: line) else { return nil }

        var usage: ClaudeTranscriptUsageSignal.AssistantUsage?
        var isPrompt = false

        switch object["type"] as? String {
        case "assistant":
            if let message = object["message"] as? [String: Any],
               let usageFields = message["usage"] as? [String: Any] {
                usage = ClaudeTranscriptUsageSignal.AssistantUsage(
                    inputTokens: JSONLineParser.intValue(usageFields["input_tokens"]),
                    outputTokens: JSONLineParser.intValue(usageFields["output_tokens"]),
                    cacheCreationTokens: JSONLineParser.intValue(usageFields["cache_creation_input_tokens"]),
                    cacheReadTokens: JSONLineParser.intValue(usageFields["cache_read_input_tokens"])
                )
            }
        case "user":
            isPrompt = isHumanPromptLine(object)
        default:
            return nil
        }

        guard usage != nil || isPrompt else { return nil }
        return ClaudeTranscriptUsageSignal(
            assistantUsage: usage,
            isHumanPrompt: isPrompt
        )
    }

    /// Determination of a user-sent prompt line, mirroring `ClaudeTranscriptParser.parseUser`:
    /// non-sidechain, non-tool_result, has promptId, origin absent or human, non-interrupted line.
    private static func isHumanPromptLine(_ object: [String: Any]) -> Bool {
        guard object["isSidechain"] as? Bool != true else { return false }
        if hasToolResultBlock(object["message"]) { return false }
        guard let promptID = object["promptId"] as? String, !promptID.isEmpty else { return false }
        if let origin = object["origin"] as? [String: Any], origin["kind"] as? String != "human" {
            return false
        }
        let text = promptText(object["message"])
        return text?.hasPrefix("[Request interrupted by user") != true
    }

    private static func hasToolResultBlock(_ message: Any?) -> Bool {
        guard let message = message as? [String: Any],
              let blocks = message["content"] as? [[String: Any]] else {
            return false
        }
        return blocks.contains { $0["type"] as? String == "tool_result" }
    }

    /// `message.content` may be a plain string or an array of content blocks (take the first text block).
    private static func promptText(_ message: Any?) -> String? {
        guard let message = message as? [String: Any] else { return nil }
        if let text = message["content"] as? String {
            return text
        }
        if let blocks = message["content"] as? [[String: Any]] {
            return blocks.first(where: { $0["type"] as? String == "text" })?["text"] as? String
        }
        return nil
    }
}
