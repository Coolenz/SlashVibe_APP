import Foundation

/// The current execution state of a Tool or subagent activity.
public enum ExecutionActivityState: Sendable, Equatable {
    /// The activity has started and no termination has been observed yet.
    case running

    /// The activity has terminated, but the source did not explicitly report a failure.
    case ended(at: Date)

    /// The source explicitly reports the activity failed.
    /// summary is a short failure description after normalization and redaction.
    case failed(at: Date, summary: String?)

    /// The activity was interrupted together with the turn (the reducer force-closes on turn `.aborted`),
    /// with no independent terminal signal arriving. Same name and meaning as `TurnState.aborted` — reuses the existing domain
    /// concept rather than inventing a separate activity-level `interrupted`. It is a **soft terminal**: a late real
    /// terminal signal (`.ended` / `.failed`) can refine it (see merging).
    case aborted(at: Date)

    public var isTerminal: Bool {
        switch self {
        case .running: return false
        case .ended, .failed, .aborted: return true
        }
    }

    /// Merge duplicate or out-of-order observations, while preventing a terminal activity from being reopened by a late running.
    ///
    /// `.aborted` is a soft terminal: a late `.ended` / `.failed` can override it (refining
    /// the placeholder into the real terminal state); but `.ended` / `.failed` are hard terminals and are not
    /// overridden by `.aborted` (an independent terminal signal already exists, and force-close does not rewrite it).
    public func merging(_ incoming: Self) -> Self {
        switch (self, incoming) {
        case (.running, _):
            return incoming

        case (.ended, .running), (.failed, .running), (.aborted, .running):
            return self

        case (.ended, .failed):
            return incoming

        case (.failed, .ended):
            return self

        case (.aborted, .ended), (.aborted, .failed):
            return incoming

        case (.ended, .aborted), (.failed, .aborted):
            return self

        case (.ended(let existingAt), .ended(let incomingAt)):
            return .ended(at: max(existingAt, incomingAt))

        case (
            .failed(let existingAt, let existingSummary),
            .failed(let incomingAt, let incomingSummary)
        ):
            return .failed(
                at: max(existingAt, incomingAt),
                summary: incomingSummary ?? existingSummary
            )

        case (.aborted(let existingAt), .aborted(let incomingAt)):
            return .aborted(at: max(existingAt, incomingAt))
        }
    }
}
