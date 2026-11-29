import Foundation

/// A one-shot signal that "the session has been viewed by the user".
///
/// The read layer only carries the viewed signal. The unread state (established = turn completed,
/// cleared = viewed) is composed by subscribers themselves — the device level manages read state on its own via 0x18/V5,
/// and the host-level UI uses a subscription as well when it needs an unread dot. SlashVibe does not build its own read state, and the signal is always
/// read from the provider's native state; the signal source is the Infrastructure adapter contract, and Domain only
/// carries the event:
/// - Codex: the GUI global state file `~/.codex/.codex-global-state.json`'s
///   `electron-thread-read-state-v1.unreadByIdentity` (the on-disk source of truth for GUI unread dots,
///   removed and rewritten on view; the owner's diff "disappearing edge" is this event). Local CLI threads do not enter the
///   GUI unread list and can only be cleared by jump.
/// - Claude: the change of `lastFocusedAt` in the GUI repo's `local_*.json` (written only on navigation entry,
///   calibrated from recordings — pure activation and blank clicks write nothing).
///
/// See `docs/modules/AgentMonitoring/design/read-layer.md` for details.
public struct SessionViewedEvent: Sendable, Equatable {
    public let sessionID: SessionID
    public let viewedAt: Date

    public init(sessionID: SessionID, viewedAt: Date) {
        self.sessionID = sessionID
        self.viewedAt = viewedAt
    }
}

/// Push semantics: the source keeps producing events; multiple views of the same session deliver multiple times, each an independent
/// one-shot signal, with no merging or throttling. Failure = stream termination, and the consumer stops viewed notifications.
public protocol SessionViewedSource: Sendable {
    var viewed: AsyncStream<SessionViewedEvent> { get }
}

/// Boundary failure vocabulary (the Infra adapter maps at the boundary; the stream does not throw).
public enum SessionViewedError: Error, Sendable, Equatable {
    /// The viewed-signal source is unavailable (GUI state file missing / read failed).
    case sourceUnavailable
    /// The source state structure is unrecognizable (GUI on-disk schema drift; the diff cannot be computed).
    case stateMalformed
}
