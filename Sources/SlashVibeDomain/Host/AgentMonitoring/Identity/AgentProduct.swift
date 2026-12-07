/// The product namespace that produces an agent session.
///
/// Product only answers "which agent product does this session belong to":
/// - it does not indicate whether the session runs in the CLI, Desktop or an IDE
/// - it does not indicate whether the session was observed through hooks, session files or virtual events
/// - it carries no display name, icon or install state
public enum AgentProduct: Hashable, Sendable, Codable, CaseIterable {
    /// Claude Code; same-origin sessions in the CLI and Claude Desktop use the same product.
    case claudeCode

    /// OpenAI Codex; CLI and Codex.app sessions use the same product.
    case codex

    /// OpenCode; sessions of the TUI, `opencode run` and the desktop App are all produced by the same background service and use the same product.
    case openCode

    /// A bot in the Grok Bot desktop App (`com.anysphere.sand`); each bot is one session.
    case grokBot
}
