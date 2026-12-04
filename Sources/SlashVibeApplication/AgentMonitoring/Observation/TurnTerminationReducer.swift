import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Shared turn-ending core: writes a working turn into a terminal state.
///
/// Two consumers (design/perception.md "Zombie-turn check"):
/// - `AgentObservationReducer.endTurn`: observation-driven completed / failed / aborted.
/// - `LivenessReducer`: zombie-turn death judgment (an aborted with no observation).
///
/// Common semantics: a turn already terminal or nonexistent → returns nil (callers ignore it as a duplicate);
/// otherwise resolve the remaining pending UserInput (`resolvedAtSource`), and write the terminal state
/// and `terminalPriority`. Clock advance, the completion card effect and the commit are completed by each
/// caller according to its own input shape, and are not repeated here.
internal enum TurnTerminationReducer {

    struct Result: Sendable {
        let presence: AgentPresence
        let observationState: SessionObservationState
        let drainedRequestIDs: Set<UserInputID>
    }

    /// The Turn's terminal outcome. The terminal reason is still expressed only by the cases of `TurnState`;
    /// this is just the parameter shape of the terminalization helper.
    enum Outcome: Sendable {
        case completed
        case failed
        case aborted

        func state(with completion: TurnCompletion) -> TurnState {
            switch self {
            case .completed: return .completed(completion)
            case .failed: return .failed(completion)
            case .aborted: return .aborted(completion)
            }
        }
    }

    /// Takes effect only for a working turn; returns nil if the turn does not exist or is already terminal.
    static func terminalize(
        turnID: TurnID,
        outcome: Outcome,
        completionText: String?,
        endedAt: Date,
        priority: ObservationPriority,
        presence: AgentPresence,
        observationState: SessionObservationState
    ) -> Result? {
        guard var turn = presence.turns[turnID], !turn.state.isTerminal else {
            return nil
        }

        let completion = TurnCompletion(
            text: completionText,
            endedAt: endedAt
        )
        turn.state = outcome.state(with: completion)

        // When the Turn is terminal, remaining pending requests are terminated by resolvedAtSource
        // (design/reduction.md "Turn"), and their response routes are drained.
        var log = turn.activityLog
        var drained: Set<UserInputID> = []
        for request in log.inputInbox.requests {
            // A plan approval stays pending when the turn completes: the user may not have handled it yet
            // (design/reduction.md "Plan approval"). The rule is keyed on the request kind, not on the agent;
            // a failed or aborted turn still resolves it, and so does the end of the session.
            if outcome == .completed, request.kind == .planApproval { continue }
            if log.resolveUserInput(id: request.id, resolution: .resolvedAtSource(at: endedAt)) {
                drained.insert(request.id)
            }
        }

        // When the turn is `.aborted`, force-close running tools to `.aborted` (a soft terminal
        // placeholder). Only `.aborted` triggers it — with `.completed` / `.failed` the process is still alive, and a late
        // `tool_result` can arrive, so force-close would settle it too early. Tools already `.ended` / `.failed`
        // are not overwritten (they have an independent terminal signal).
        if outcome == .aborted {
            log.forceCloseRunningTools(at: endedAt)
        }

        turn.activityLog = log

        var state = observationState
        state.turnStates[turnID]?.terminalPriority = priority

        return Result(
            presence: presence.replacingTurn(turn),
            observationState: state,
            drainedRequestIDs: drained
        )
    }
}
