/// The Desktop App / IDE that SlashVibe can recognize and jump back to.
///
/// ApplicationHost denotes the GUI application hosting the session, not the AgentProduct that produces the session.
/// Bundle identifier, app lookup and activation are handled by Infrastructure.
public enum ApplicationHost: Hashable, Sendable, Codable {
    case claudeDesktop
    case codexApp
    case visualStudioCode
    case grokBot
}
