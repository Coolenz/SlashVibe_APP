/// Terminal products SlashVibe can recognize and jump back to.
///
/// TerminalHost denotes the host terminal the user sees, not the underlying window identifier:
/// - bundle identifier and app lookup belong to Infrastructure
/// - tmux is a multiplexer inside the host, represented by TerminalJumpAnchor
/// - IDEs such as VS Code are represented by ApplicationJumpAnchor
public enum TerminalHost: Hashable, Sendable, Codable {
    case appleTerminal
    case iTerm
    case ghostty
    case warp
    case wezTerm
}
