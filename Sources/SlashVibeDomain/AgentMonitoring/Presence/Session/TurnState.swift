import Foundation

/// The execution state of the current turn of an agent session.
///
/// Waiting on permission / question is not expressed here; TurnActivityLog is the single source of truth for it.
/// Session end is also not a turn state; after it ends the session should be removed from the active Presence set.
public enum TurnState: Sendable, Equatable {
    /// The Turn is running; startedAt and activity details are held by the Turn.
    case working(lastActivityAt: Date)

    /// The most recent turn ended successfully; the session can still start the next turn.
    case completed(TurnCompletion)

    /// The most recent turn failed; the session can still start the next turn.
    case failed(TurnCompletion)

    /// The most recent turn was actively interrupted by the user; the session can still start the next turn.
    case aborted(TurnCompletion)

    public var isTerminal: Bool {
        switch self {
        case .working: return false
        case .completed, .failed, .aborted: return true
        }
    }
}
