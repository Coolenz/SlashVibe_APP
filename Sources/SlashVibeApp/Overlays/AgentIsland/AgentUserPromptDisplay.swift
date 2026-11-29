import Foundation
import SlashVibeDomain

/// The display rules by which each agent product presents the raw user prompt as "the text the user actually said".
///
/// The harness wraps a user submission into a prompt with an attachment list / request marker (confirmed: Codex's
/// `# Files mentioned by the user:` + request marker; `## My request for Codex:` and
/// `## My request:` (pasted-image form) both come from real rollout captures). Stripping is a pure display rule: Domain / Registry keep the raw text (information
/// is not lost; attachments can be parsed from the raw text at any time if they are to be shown later), and only the Island interprets it through
/// this interface at the moment of rendering.
///
/// Only confirmed markers are recognized; unknown formats are not speculatively stripped — unverified wrappers keep their original text, so user
/// text is not deleted by mistake. With no wrapper, the text is returned as is.
protocol AgentUserPromptDisplayRule {
    /// Get the user text for display from the raw submitted text.
    static func userPromptText(from raw: String) -> String
}

/// Codex display rule: strip the attachment wrapper before the request marker.
enum CodexUserPromptDisplay: AgentUserPromptDisplayRule {
    /// The two confirmed request marker versions are not substrings of each other; strip at the earliest occurrence.
    /// A pasted-image request goes through `Image attachment: true` + `## My request:`.
    static let requestMarkers = ["## My request:", "## My request for Codex:"]

    static func userPromptText(from raw: String) -> String {
        guard let markerRange = requestMarkers
            .compactMap({ raw.range(of: $0) })
            .min(by: { $0.lowerBound < $1.lowerBound })
        else { return raw }
        return String(raw[markerRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Claude Code display rule: no confirmed wrapper format yet, displayed as is.
enum ClaudeUserPromptDisplay: AgentUserPromptDisplayRule {
    static func userPromptText(from raw: String) -> String { raw }
}

/// OpenCode display rule: the 2.2.5 sample shows no wrapper header (the user message of `session.updated` stores the raw text directly),
/// displayed as is.
enum OpenCodeUserPromptDisplay: AgentUserPromptDisplayRule {
    static func userPromptText(from raw: String) -> String { raw }
}

/// Entry point of the display rules dispatched by product (a single dispatch point, exclusive to the App projection layer).
enum AgentUserPromptDisplay {
    static func userPromptText(for product: AgentProduct, from raw: String) -> String {
        switch product {
        case .claudeCode: return ClaudeUserPromptDisplay.userPromptText(from: raw)
        case .codex: return CodexUserPromptDisplay.userPromptText(from: raw)
        case .openCode: return OpenCodeUserPromptDisplay.userPromptText(from: raw)
        case .grokBot: return raw
        }
    }
}
