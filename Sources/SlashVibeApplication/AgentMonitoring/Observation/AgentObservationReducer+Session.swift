import Foundation
import SlashVibeDomain

extension AgentObservationReducer {
    // MARK: - Creating content rows

    /// Branch when there is no content row: content row creation rules (design/perception.md "A2.1 Bookkeeping"). An existence declaration
    /// (SessionStart bundle: started / descriptor / jumpAnchor, any evidence) and
    /// turn / activity content (any evidence) can both open a content row; opening a row is only a candidate — presence
    /// facts can only be written by the presence fold (contact / probe / sourceEnd), and persisted evidence structurally
    /// cannot reach the presence table, so there is no need to gate by evidence. Policy snapshots / session shape / ending are not existence declarations
    /// and do not open content rows.
    static func createRecord(
        _ observation: AgentObservation,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        switch observation.payload {
        case .session(let sessionObs):
            switch sessionObs {
            case .started, .descriptor, .jumpAnchor:
                let created = makeCreatedSession(
                    observation,
                    descriptor: sessionObs.descriptorValue,
                    jumpAnchor: sessionObs.jumpAnchorValue,
                    evidence: .persistedRecord
                )
                var next = registry
                next.upsert(presence: created.presence, state: created.observationState)
                return applied(observation, registry: next, effects: [])
            case .approvalPolicy, .surface, .ended:
                return ignore(observation, reason: .stale, in: registry)
            }

        case .turn, .activity:
            let created = makeCreatedSession(
                observation,
                descriptor: nil,
                jumpAnchor: nil,
                evidence: observation.evidence
            )
            var next = registry
            next.upsert(presence: created.presence, state: created.observationState)
            return reduceForKnownSession(
                observation,
                presence: created.presence,
                observationState: created.observationState,
                in: next
            )
        }
    }

    static func makeCreatedSession(
        _ observation: AgentObservation,
        descriptor: SessionDescriptorObservation?,
        jumpAnchor: JumpAnchor?,
        evidence: AgentObservationEvidence
    ) -> (presence: AgentPresence, observationState: SessionObservationState) {
        var session = SessionDescriptor(id: observation.sessionID)
        var titlePriority: ObservationPriority?
        var workingDirectoryPriority: ObservationPriority?

        if let descriptor {
            let priority = ObservationPriority(
                occurredAt: observation.occurredAt,
                evidence: evidence
            )
            if descriptor.title != nil {
                session.title = descriptor.title
                titlePriority = priority
            }
            if descriptor.workingDirectory != nil {
                session.workingDirectory = descriptor.workingDirectory
                workingDirectoryPriority = priority
            }
        }

        var presence = AgentPresence(session: session)
        presence.jumpAnchor = jumpAnchor

        let observationState = SessionObservationState(
            latestAcceptedOccurredAt: observation.occurredAt,
            titlePriority: titlePriority,
            workingDirectoryPriority: workingDirectoryPriority,
            jumpAnchorPriority: jumpAnchor == nil
                ? nil
                : ObservationPriority(occurredAt: observation.occurredAt, evidence: evidence),
            turnStates: [:]
        )
        return (presence, observationState)
    }

    // MARK: - Session-level observations

    static func reduceSession(
        _ observation: AgentObservation,
        sessionObs: SessionObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        switch sessionObs {
        case .started:
            return ignore(observation, reason: .duplicate, in: registry)

        case .descriptor(let descObs):
            return mergeDescriptor(
                observation,
                descObs: descObs,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .jumpAnchor(let anchor):
            return mergeJumpAnchor(
                observation,
                anchor: anchor,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .approvalPolicy(let mode, let raw, let reviewer):
            return mergeApprovalPolicy(
                observation,
                mode: mode,
                raw: raw,
                reviewer: reviewer,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .surface(let surface):
            return mergeSurface(
                observation,
                surface: surface,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .ended:
            // End bookkeeping is intercepted before record(_:verdict:in:) dispatches the payload (the presence fold needs to pick the
            // sourceEnd input), so the payload dispatch cannot reach here.
            preconditionFailure("session.ended must be dispatched by record(_:verdict:in:)")
        }
    }

    static func mergeDescriptor(
        _ observation: AgentObservation,
        descObs: SessionDescriptorObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let newPriority = ObservationPriority(
            occurredAt: observation.occurredAt,
            evidence: observation.evidence
        )

        var session = presence.session
        var state = observationState
        var changed = false

        if let newTitle = descObs.title {
            switch shouldReplace(
                new: (newTitle, newPriority),
                existing: (session.title, state.titlePriority)
            ) {
            case .replace:
                session.title = newTitle
                state.titlePriority = newPriority
                changed = true
            case .keep:
                break
            case .conflict:
                return reject(observation, reason: .samePriorityContentConflict, in: registry)
            }
        }

        if let newCwd = descObs.workingDirectory {
            switch shouldReplace(
                new: (newCwd, newPriority),
                existing: (session.workingDirectory, state.workingDirectoryPriority)
            ) {
            case .replace:
                session.workingDirectory = newCwd
                state.workingDirectoryPriority = newPriority
                changed = true
            case .keep:
                break
            case .conflict:
                return reject(observation, reason: .samePriorityContentConflict, in: registry)
            }
        }

        var nextPresence = presence
        nextPresence.session = session
        state = advanceClock(observation, state: state)
        return commit(
            observation,
            presence: nextPresence,
            observationState: state,
            changed: changed,
            in: registry
        )
    }

    static func mergeJumpAnchor(
        _ observation: AgentObservation,
        anchor: JumpAnchor,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let newPriority = ObservationPriority(
            occurredAt: observation.occurredAt,
            evidence: observation.evidence
        )

        switch shouldReplaceJumpAnchor(
            new: (anchor, newPriority),
            existing: (presence.jumpAnchor, observationState.jumpAnchorPriority)
        ) {
        case .replace:
            var nextPresence = presence
            nextPresence.jumpAnchor = anchor
            var state = observationState
            state.jumpAnchorPriority = newPriority
            state = advanceClock(observation, state: state)
            return commit(
                observation,
                presence: nextPresence,
                observationState: state,
                changed: true,
                in: registry
            )
        case .keep:
            return ignore(observation, reason: .duplicate, in: registry)
        case .conflict:
            return reject(observation, reason: .samePriorityContentConflict, in: registry)
        }
    }

    /// Policy snapshot merge: observations carrying the `orderingStream` marker are compared only with the in-stream clock (not comparable
    /// across sources), and the rest are compared with `latestAcceptedOccurredAt`; a late old snapshot does not roll back
    /// an already accepted new value; identical values are idempotent. A mode switch mid-session is naturally overridden by the newer snapshot.
    static func mergeApprovalPolicy(
        _ observation: AgentObservation,
        mode: ApprovalMode,
        raw: RawApprovalPolicy?,
        reviewer: ApprovalsReviewer,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let stream = observation.orderingStream
        let policyClock = stream
            .map { observationState.orderingStreams[$0] ?? .distantPast }
            ?? observationState.latestAcceptedOccurredAt
        guard observation.occurredAt >= policyClock else {
            return ignore(observation, reason: .stale, in: registry)
        }
        var state = observationState
        if let stream {
            state.orderingStreams[stream] = observation.occurredAt
        }
        if presence.approvalMode == mode,
           presence.approvalsReviewer == reviewer,
           presence.rawApprovalPolicy == raw {
            var next = registry
            next.upsert(presence: presence, state: state)
            return ignore(observation, reason: .duplicate, in: next)
        }

        var nextPresence = presence
        nextPresence.approvalMode = mode
        nextPresence.approvalsReviewer = reviewer
        nextPresence.rawApprovalPolicy = raw
        state = advanceClock(observation, state: state)
        return commit(
            observation,
            presence: nextPresence,
            observationState: state,
            changed: true,
            in: registry
        )
    }

    /// Session shape merge: last-writer-wins, identical values idempotent. The shape is only
    /// decided at rollout discovery registration (window held / GUI running, both liveness evidence at the discovery moment), with no out-of-order old values to guard against
    /// rolling back, so no ObservationPriority bookkeeping is done.
    static func mergeSurface(
        _ observation: AgentObservation,
        surface: SessionSurface,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        guard presence.surface != surface else {
            return ignore(observation, reason: .duplicate, in: registry)
        }

        var nextPresence = presence
        nextPresence.surface = surface
        let state = advanceClock(observation, state: observationState)
        return commit(
            observation,
            presence: nextPresence,
            observationState: state,
            changed: true,
            in: registry
        )
    }

    /// End bookkeeping (design/perception.md "A2.2 End and presence contact"): an end earlier than the accepted time
    /// is stale; a candidate never contacted that receives a source-side end is removed without trace — the candidate was never displayed, and keeping a record would only
    /// block legitimate rediscovery later; otherwise content is sealed untouched, and `endedAt` is written by the subsequent presence fold recording
    /// sourceEnd (`ContentFold.sourceEndAt`). Completion withdrawal is re-issued by `DisplayEffectGate` according to changes in the display
    /// set.
    static func endSession(
        _ observation: AgentObservation,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> ContentFold {
        if observation.occurredAt < observationState.latestAcceptedOccurredAt {
            return ContentFold(
                reduction: ignore(observation, reason: .stale, in: registry),
                sourceEndAt: nil)
        }

        var next = registry
        let sourceEndAt: Date?
        if registry.hasEverBeenInContact(observation.sessionID) {
            sourceEndAt = observation.occurredAt
        } else {
            next.remove(observation.sessionID)
            sourceEndAt = nil
        }
        return ContentFold(
            reduction: applied(observation, registry: next, effects: []),
            sourceEndAt: sourceEndAt)
    }
}
