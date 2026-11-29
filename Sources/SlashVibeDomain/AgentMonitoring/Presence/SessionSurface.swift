/// Session surface: where the user interacts with this agent session (GUI desktop app / terminal CLI).
///
/// Determined once by rollout discovery at registration (window held → CLI; not held and GUI running → GUI),
/// it is the common source of facts for jump-anchor derivation and hook lane yielding, replacing each one's on-the-spot
/// sniffing of the hook frame environment (the codex engine replays a session environment snapshot when it launches hooks, so frame-level sniffing is unreliable). It describes
/// "where the human is", orthogonal to the approval policy's "whether a human is needed" (`approvalsAutoDecided`).
public enum SessionSurface: Sendable, Equatable, Codable {
    /// GUI desktop app: deep links are reachable, and approvals go through the native IPC side path (hook lane yields).
    case gui
    /// Terminal CLI: approvals go through the hook writeback card.
    case cli
    /// Undetermined: used only as the initial Presence state, never carried by an observation; hook lane yielding treats it as
    /// GUI for safety (yield), and for a CLI session in the race window before registration completes, the approval falls back to the terminal
    /// prompt.
    case unknown
}
