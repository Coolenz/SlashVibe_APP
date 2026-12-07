import Foundation

/// App-level agent product identity with presentation metadata.
///
/// `AgentProduct` identifies monitored sessions. This enum supplies presentation
/// metadata for Token metrics and Mac views.
public enum AgentProvider: String, Sendable, Equatable, CaseIterable, Codable, Identifiable {
    case claudeCode
    case codexCLI
    case geminiCLI
    case codexApp

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode:
            return "Claude Code CLI"
        case .codexCLI:
            return "Codex CLI"
        case .geminiCLI:
            return "Gemini CLI"
        case .codexApp:
            return "Codex.app"
        }
    }

    public var shortLabel: String {
        switch self {
        case .claudeCode:
            return "Claude"
        case .codexCLI:
            return "Codex"
        case .geminiCLI:
            return "Gemini"
        case .codexApp:
            return "Codex.app"
        }
    }

    public var symbolName: String {
        switch self {
        case .claudeCode:
            return "sparkles.rectangle.stack"
        case .codexCLI:
            return "terminal"
        case .geminiCLI:
            return "diamond"
        case .codexApp:
            return "macwindow"
        }
    }
}
