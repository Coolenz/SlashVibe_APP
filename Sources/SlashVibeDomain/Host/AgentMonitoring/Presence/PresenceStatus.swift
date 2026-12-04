/// The current primary status of an agent presence that Island shows externally.
///
/// PresenceStatus is not an independently mutable source of truth; it is derived each time from the most recent Turn.
public enum PresenceStatus: Sendable, Equatable {
    case ready
    case working
    case needsApproval
    case needsAnswer
    case completed
    case failed
    case aborted

    public init(turn: Turn?) {
        let inputInbox = turn?.inputInbox ?? UserInputInbox()

        // Priority: plan approval → tool approval → userAction → question.
        // plan approval / userAction both project to .needsApproval, with no new independent state
        // (needsApproval's semantics are the generalized "agent is waiting on the user"; card faces and copy are
        // distinguished by Presentation per kind).
        if !inputInbox.pendingPlanApprovals.isEmpty {
            self = .needsApproval
            return
        }

        if !inputInbox.pendingApprovals.isEmpty {
            self = .needsApproval
            return
        }

        if !inputInbox.pendingUserActions.isEmpty {
            self = .needsApproval
            return
        }

        if inputInbox.nextQuestion != nil {
            self = .needsAnswer
            return
        }

        guard let turn else {
            self = .ready
            return
        }

        switch turn.state {
        case .working:
            // A persisted replay could not record the executor; after an app restart the turn's process
            // is unknown. Report ready (not working) until later turn/activity evidence arrives.
            self = turn.executorUnverifiedAt == nil ? .working : .ready
        case .completed:
            self = .completed
        case .failed:
            self = .failed
        case .aborted:
            self = .aborted
        }
    }
}
