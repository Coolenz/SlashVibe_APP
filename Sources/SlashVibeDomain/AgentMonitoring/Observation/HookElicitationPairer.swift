import Foundation

/// Claude form hooks have no request ID. Keep one reminder per service while any
/// form is pending, then give the next batch a fresh identity. URL hooks already
/// carry a native ID and pass through unchanged.
///
/// Adapter contract: the requestKey of a form-elicitation request carries the `claude-elicitation-form:` prefix
/// (the key space of `ClaudeObservationAdapter`); the batch key produced by pairing is
/// `claude-elicitation-batch:<frameID>`.
public struct HookElicitationPairer {
    private struct Batch {
        let requestKey: String
        var pendingCount: Int
    }

    private var batches: [UserInputID: Batch] = [:]
    private var seenFrames: [TurnID: Set<String>] = [:]

    public init() {}

    public mutating func apply(_ observations: [AgentObservation], frameID: String) -> [AgentObservation] {
        observations.compactMap { observation in
            switch observation.payload {
            case .session(.ended):
                batches = batches.filter { $0.key.sessionID != observation.sessionID }
                seenFrames = seenFrames.filter { $0.key.sessionID != observation.sessionID }
            case .turn(let turnKey, _, .completed),
                 .turn(let turnKey, _, .failed),
                 .turn(let turnKey, _, .aborted):
                let turnID = TurnID(sessionID: observation.sessionID, turnKey: turnKey)
                batches = batches.filter { $0.key.turnID != turnID }
                seenFrames.removeValue(forKey: turnID)
            case .activity(let turnKey, .userInput(let input))
                where input.kind == .userAction && input.requestKey.hasPrefix("claude-elicitation-form:"):
                return bind(observation, input: input, turnKey: turnKey, frameID: frameID)
            default:
                break
            }
            return observation
        }
    }

    private mutating func bind(
        _ observation: AgentObservation,
        input: UserInputActivityObservation,
        turnKey: String,
        frameID: String
    ) -> AgentObservation? {
        let turnID = TurnID(sessionID: observation.sessionID, turnKey: turnKey)
        guard seenFrames[turnID, default: []].insert(frameID).inserted else { return nil }
        let group = UserInputID(turnID: turnID, kind: .userAction, requestKey: input.requestKey)
        let requestKey: String
        let update: UserInputActivityUpdate

        switch input.update {
        case .requested(.userAction(let request)):
            if var batch = batches[group] {
                batch.pendingCount += 1
                batches[group] = batch
                return nil
            }
            requestKey = "claude-elicitation-batch:\(frameID)"
            batches[group] = Batch(requestKey: requestKey, pendingCount: 1)
            update = .requested(.userAction(UserActionRequestObservation(
                elicitationKey: requestKey,
                server: request.server,
                responseCapability: request.responseCapability,
                prompt: request.prompt
            )))
        case .resolved:
            // A result without an observed request cannot identify a form to close.
            guard var batch = batches[group] else { return nil }
            batch.pendingCount -= 1
            if batch.pendingCount > 0 {
                batches[group] = batch
                return nil
            }
            requestKey = batch.requestKey
            batches.removeValue(forKey: group)
            update = .resolved(.resolvedAtSource)
        default:
            preconditionFailure("Claude form reminder requires a request or result")
        }

        return AgentObservation(
            sessionID: observation.sessionID,
            occurredAt: observation.occurredAt,
            observedAt: observation.observedAt,
            evidence: observation.evidence,
            payload: .activity(turnKey: turnKey, observation: .userInput(UserInputActivityObservation(
                requestKey: requestKey, kind: .userAction, update: update
            )))
        )
    }
}
