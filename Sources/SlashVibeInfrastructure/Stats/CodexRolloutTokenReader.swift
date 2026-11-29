import Foundation
import SlashVibeDomain

/// Token statistics signals of a single Codex rollout line (extracted line by line; accumulated state belongs to
/// `SessionTokenUsageTracker`, and the reader does not hold the full text).
public struct CodexRolloutUsageSignal: Sendable, Equatable {
    /// Cumulative usage of the token_count event (`payload.info.total_token_usage`).
    /// Consumed line by line with "keep the latest" semantics — per-turn `last_token_usage` is not used,
    /// because Codex resends it unchanged on rate-limit-only updates (openai/codex#14489).
    public struct CumulativeUsage: Sendable, Equatable {
        public let inputTokens: Int
        public let outputTokens: Int
        public let totalTokens: Int

        public init(inputTokens: Int, outputTokens: Int, totalTokens: Int) {
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.totalTokens = totalTokens
        }
    }

    public let cumulativeUsage: CumulativeUsage?
    /// The signal that the user sent a prompt; both rollout envelopes are recognized: `event_msg/user_message`
    /// with a non-empty message; the `UserMessage` item of `event_msg/item_completed` (the unified envelope since Codex CLI
    /// 0.149, from which `CodexRolloutParser` likewise emits .taskStarted).
    /// The async-question answer envelope is also a message sent by the user and is counted — the statistic's basis is the user message count.
    public let isHumanPrompt: Bool

    public init(cumulativeUsage: CumulativeUsage?, isHumanPrompt: Bool) {
        self.cumulativeUsage = cumulativeUsage
        self.isHumanPrompt = isHumanPrompt
    }
}

/// Token statistics line signal extraction for Codex rollout JSONL (a pure-function facade).
public enum CodexRolloutTokenReader {

    /// Parse one line into signals meaningful to token statistics; irrelevant lines return nil.
    public static func signal(fromLine line: String) -> CodexRolloutUsageSignal? {
        guard let object = JSONLineParser.jsonObject(from: line) else { return nil }

        var usage: CodexRolloutUsageSignal.CumulativeUsage?
        var isPrompt = false

        switch object["type"] as? String {
        case "event_msg":
            let payload = object["payload"] as? [String: Any] ?? [:]
            switch payload["type"] as? String {
            case "token_count":
                let info = payload["info"] as? [String: Any] ?? [:]
                if let totalUsage = info["total_token_usage"] as? [String: Any] {
                    usage = cumulativeUsage(from: totalUsage)
                }
            case "user_message":
                isPrompt = JSONLineParser.nonEmptyString(payload["message"]) != nil
            case "item_completed":
                let item = payload["item"] as? [String: Any] ?? [:]
                if item["type"] as? String == "UserMessage" {
                    isPrompt = joinedItemText(item["content"]) != nil
                }
            default:
                break
            }
        default:
            break
        }

        guard usage != nil || isPrompt else { return nil }
        return CodexRolloutUsageSignal(
            cumulativeUsage: usage,
            isHumanPrompt: isPrompt
        )
    }

    /// The `item.content` array concatenates all `text` fields (`UserMessage` items have `type:"text"`,
    /// `AgentMessage` items have `type:"Text"`; items without text such as images naturally fall through).
    /// Semantics are the same as the private helper of the same name in `CodexRolloutParser`.
    private static func joinedItemText(_ content: Any?) -> String? {
        guard let items = content as? [[String: Any]] else { return nil }
        return JSONLineParser.nonEmptyString(
            items.compactMap { $0["text"] as? String }.joined())
    }

    /// When total_tokens is missing or 0, fall back to input+output.
    private static func cumulativeUsage(from dictionary: [String: Any]) -> CodexRolloutUsageSignal.CumulativeUsage {
        let inputTokens = JSONLineParser.intValue(dictionary["input_tokens"])
        let outputTokens = JSONLineParser.intValue(dictionary["output_tokens"])
        let explicitTotal = JSONLineParser.intValue(dictionary["total_tokens"])
        return CodexRolloutUsageSignal.CumulativeUsage(
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            totalTokens: explicitTotal > 0 ? explicitTotal : inputTokens + outputTokens
        )
    }
}
