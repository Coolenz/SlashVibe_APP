/// A Desktop App / IDE jump target that Infrastructure can execute directly.
///
/// Each case corresponds to a real product capability that exists today, and does not store platform execution details such as bundle identifier,
/// URL scheme or CLI path.
public enum ApplicationJumpAnchor: Sendable, Equatable, Codable {
    /// Can only activate the app; does not promise to locate a specific session or window.
    case application(ApplicationHost)

    /// Open the corresponding Codex.app conversation via the Codex thread ID.
    case codexThread(id: String)

    /// Match and activate the corresponding Visual Studio Code window via the working directory.
    case visualStudioCodeWindow(workingDirectory: String)

    /// Jump precisely to a Claude Desktop session via cliSessionId.
    ///
    /// The executor is **fire-only**: `claude://resume?session=<fireID>` itself activates
    /// Claude and focuses the window (`V.show()/focus()` at the end of the `open-url` handler), so no
    /// raise is needed (Claude Desktop is a single-window Electron app, with no per-session window to raise).
    /// `sessionID` = cliSessionId = the transcript uuid, the session ownership key; before firing, the executor
    /// looks up the GUI repository to resolve it into the GUI `sessionId` (`local_<uuid>` with the prefix stripped) — only the
    /// GUI sessionId hits the dedup key of `importCliSession`; using cliSessionId would trigger
    /// importing a new one (a duplicate "General coding session" entry). On resolution failure → degrade to activating the app.
    /// The fallback uses `.application(.claudeDesktop)` (activate the app only).
    case claudeDesktopSession(sessionID: String)

    /// Open the corresponding bot conversation in Grok Bot via the bot ID.
    case grokBot(id: String)
}
