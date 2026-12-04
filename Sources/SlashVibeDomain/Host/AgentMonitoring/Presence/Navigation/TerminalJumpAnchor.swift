/// A terminal jump target that Infrastructure can execute directly.
///
/// Each case carries the data needed to complete the corresponding jump, keeps no raw environment evidence,
/// and does not allow the host and the locating method to form an invalid combination.
public enum TerminalJumpAnchor: Sendable, Equatable, Codable {
    /// Can only activate the host terminal; does not promise to locate a specific session.
    case application(TerminalHost)

    /// Jump precisely to an iTerm session (the hook path uses the session id).
    case iTermSession(id: String)

    /// Jump precisely to an iTerm session (the rebuild path uses the tty device; the process environment cannot get the session id,
    /// but the tty is the only reliable primary signal).
    case iTermSessionByTty(tty: String)

    /// Jump precisely to a Terminal.app tab via TTY.
    case appleTerminalTab(tty: String)

    /// Select the tmux pane and activate the host terminal that carries it.
    case tmuxPane(host: TerminalHost, id: String)

    /// Jump to a session in the OpenCode TUI. One TUI can switch between sessions; the executor, by `sessionID`,
    /// picks the TUI that carries it from the TUI's reported records, first locates the terminal that TUI is in, then makes the TUI switch to that session;
    /// when no TUI can be picked it reports `.targetNotFound`. `host` is the terminal carrying the TUI when the anchor was issued,
    /// used for the island card label and for excluding the target terminal when jumping back for recovery.
    case openCodeSession(host: TerminalHost, sessionID: String)
}
