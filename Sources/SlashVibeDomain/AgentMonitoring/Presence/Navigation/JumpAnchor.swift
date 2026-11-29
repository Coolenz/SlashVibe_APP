/// A target reference that can take the user back to where the agent session lives.
///
/// JumpAnchor only describes "where to jump to" and does not contain:
/// - the method that performs the jump
/// - jump results or errors
/// - placeholder states for a missing/unknown anchor
///
/// When there is no reliable target, AgentPresence should hold nil rather than construct an unknown anchor.
public enum JumpAnchor: Sendable, Equatable, Codable {
    /// A session, tab or pane in a terminal.
    case terminal(TerminalJumpAnchor)

    /// A session, window or workspace in a Desktop App or IDE.
    case application(ApplicationJumpAnchor)
}
