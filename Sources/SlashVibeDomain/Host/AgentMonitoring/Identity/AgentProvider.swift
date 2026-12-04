import Foundation

/// App-level agent product identity with presentation metadata.
///
/// Distinct from the pure `AgentProduct` in `AgentMonitoring/Identity/`:
/// `AgentProduct` is the monitor's internal identity (3 cases, no display data),
/// while `AgentProvider` is the richer app-level enum used by the embedded
/// hardware display (CDC wire `providerCode`), Stats, Settings integration
/// pages, Voice demo, and Diagnostics. The two intentionally coexist.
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
