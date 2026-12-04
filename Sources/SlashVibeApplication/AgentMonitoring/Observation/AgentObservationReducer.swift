import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Agent Monitor observation reducer: a pure function that reduces one `AgentObservation` into
/// the next state of `AgentPresenceIndex` and produces effects for the coordinator to execute.
///
/// The reducer executes no side effects, does not call `Date()`, and holds no state; all time comes from the observation.
/// The coordinator is responsible for calling this reducer serially, executing effects, and publishing snapshots.
///
/// **Bookkeeping model** (design/perception.md "Display formula", "Bookkeeping"): this reducer
/// only does content folding — merging an observation's content into the content table, and classifying presence facts (direct activity
/// messages, source-side end) into `PresenceInput` for the presence fold (`PresenceReducer`) to book.
/// Display is derived by the formula of `AgentPresenceIndex` (display = present ∧ fresh), and completion notification / withdrawal is decided by
/// `DisplayEffectGate` from the before/after difference of the display set; there are no slot transitions and no admission phase here.
/// - Direct activity messages (`.turn` / `.activity` = UserPromptSubmit / PreToolUse / … /
///   PermissionRequest) are presence facts: triggered only by real user input / real tool execution.
/// - The SessionStart bundle (`.session` started / descriptor / jumpAnchor) is an existence declaration,
///   not a presence fact: a process initialization event that transient / enumeration processes also trigger (Claude #23932 phantom).
///   A phantom session_id never has activity messages, so it is structurally never present.
/// - Persisted records only merge content, and opening a content row is also a candidate — presence facts can only be written by direct evidence /
///   probes / source-side end, and persisted records structurally cannot reach the presence table.
///
/// Turn tree model: a session holds `turns: [TurnID: Turn]`. A main turn (parentTurnID == nil) is
/// at most one; subagent turns (parentTurnID != nil) live independently. A new main turn start replaces the old main turn,
/// but subagent turns are kept. A subagent start also creates a spawn record in the parent turn's activityLog (side effect).
public enum AgentObservationReducer {

    /// Output of content folding: the reduction result + the input choice for the presence fold. A non-nil `sourceEndAt` means
    /// the content fold accepted a source-side end of a previously contacted session — the presence fold records sourceEnd instead (writes
    /// `endedAt`), rather than the default contact / tick.
    struct ContentFold {
        let reduction: AgentObservationReduction
        let sourceEndAt: Date?
    }

    /// Reduce one observation: content admission judgment of the presence fold (pure query) → content merge →
    /// presence bookkeeping / clock advance / close-out → gate user-visible effects by the before/after difference of the display set.
    ///
    /// Stale input (judged `.stale`) does not feed contact — judgment and bookkeeping share one source (a contact refresh is
    /// the revival), and an input that cannot reopen would revive out of nowhere if it refreshed contact.
    public static func reduce(
        _ observation: AgentObservation,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let decision = PresenceInput.contentDecision(for: observation, in: registry)
        let folded = record(observation, decision: decision, in: registry)
        var next = folded.reduction.registry
        clearExecutorUnverified(observation, in: &next)
        let input = folded.sourceEndAt.map {
            PresenceInput.sourceEnd(observation.sessionID, endedAt: $0, arrivedAt: observation.observedAt)
        } ?? (isStale(decision) ? nil : PresenceInput.contact(from: observation))
            ?? PresenceInput.tick(arrivedAt: observation.observedAt)
        PresenceReducer.ingest(input, into: &next)
        let effects = DisplayEffectGate.reconcile(
            before: registry,
            after: next,
            isDirectInput: observation.evidence == .directEvent,
            effects: folded.reduction.effects
        )
        return AgentObservationReduction(
            registry: next, disposition: folded.reduction.disposition, effects: effects)
    }

    /// A persisted replay cannot know the turn's executor. Later turn/activity evidence proves the turn is
    /// active again: a direct event always does; a persisted record must be newer than the replay time.
    private static func clearExecutorUnverified(
        _ observation: AgentObservation,
        in registry: inout AgentPresenceIndex
    ) {
        let turnKey: String
        switch observation.payload {
        case .turn(let key, _, _), .activity(let key, _):
            turnKey = key
        case .session:
            return
        }
        let turnID = TurnID(sessionID: observation.sessionID, turnKey: turnKey)
        guard let record = registry[observation.sessionID],
              var turn = record.presence.turns[turnID],
              let unverifiedAt = turn.executorUnverifiedAt else { return }
        guard observation.evidence == .directEvent || observation.occurredAt > unverifiedAt else {
            return
        }
        turn.executorUnverifiedAt = nil
        registry.upsert(
            presence: record.presence.replacingTurn(turn),
            state: record.state
        )
    }

    /// Pattern matching for the stale judgment (`.stale` carries an associated value, so `==` is unavailable).
    private static func isStale(_ decision: PresenceInput.ContentDecision) -> Bool {
        if case .stale = decision { return true }
        return false
    }

    /// Content fold dispatch (design/perception.md "Bookkeeping" "Revoking an end").
    ///
    /// Disposition is driven by the presence fold's content admission judgment; this function does not read the contact ledger:
    /// - An ended record (previously contacted ∧ now not present, both computed on the fly) can be reopened (resume) only by a direct input
    ///   no earlier than the expiry (source-side end ?? computed expiry): the whole record is reset (both rows deleted)
    ///   and then rebuilt from this input by the content row creation rules — a direct activity message then goes on screen via the presence fold recording activity
    ///   contact, and a SessionStart bundle only builds a candidate and waits for evidence. The reset comes before bookkeeping, so that the rebuilt
    ///   presence row can carry the revival contact;
    /// - Inputs that cannot reopen (persisted evidence, direct earlier than the expiry, duplicate end / policy snapshot /
    ///   session shape) are refused merging: during the end-not-flipped period old content is sealed, and neither persisted replay nor late traffic gets in.
    private static func record(
        _ observation: AgentObservation,
        decision: PresenceInput.ContentDecision,
        in registry: AgentPresenceIndex
    ) -> ContentFold {
        switch decision {
        case .stale(let duplicate):
            return ContentFold(
                reduction: ignore(observation, reason: duplicate ? .duplicate : .stale, in: registry),
                sourceEndAt: nil)
        case .revive:
            var reopened = registry
            reopened.remove(observation.sessionID)
            return ContentFold(
                reduction: createRecord(observation, in: reopened),
                sourceEndAt: nil)
        case .merge:
            guard let existing = registry[observation.sessionID] else {
                return ContentFold(
                    reduction: createRecord(observation, in: registry),
                    sourceEndAt: nil)
            }
            if case .session(.ended) = observation.payload {
                return endSession(observation, observationState: existing.state, in: registry)
            }
            return ContentFold(
                reduction: reduceForKnownSession(
                    observation,
                    presence: existing.presence,
                    observationState: existing.state,
                    in: registry
                ),
                sourceEndAt: nil)
        }
    }

    // MARK: - Known session dispatch

    /// Payload dispatch for an existing record. The merge logic is unaware of presence facts, and write-back does not distinguish phases.
    static func reduceForKnownSession(
        _ observation: AgentObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        switch observation.payload {
        case .session(let sessionObs):
            return reduceSession(
                observation,
                sessionObs: sessionObs,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .turn(let turnKey, let parentTurnKey, let turnObs):
            return reduceTurn(
                observation,
                turnKey: turnKey,
                parentTurnKey: parentTurnKey,
                turnObs: turnObs,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .activity(let turnKey, let activityObs):
            return reduceActivity(
                observation,
                turnKey: turnKey,
                activityObs: activityObs,
                presence: presence,
                observationState: observationState,
                in: registry
            )
        }
    }

    // MARK: - Result builders

    static func applied(
        _ observation: AgentObservation,
        registry: AgentPresenceIndex,
        effects: [AgentMonitorEffect]
    ) -> AgentObservationReduction {
        AgentObservationReduction(
            registry: registry,
            disposition: .applied,
            effects: effects
        )
    }

    static func ignore(
        _ observation: AgentObservation,
        reason: AgentObservationIgnoreReason,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        AgentObservationReduction(
            registry: registry,
            disposition: .ignored(reason),
            effects: []
        )
    }

    static func reject(
        _ observation: AgentObservation,
        reason: AgentObservationRejection,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        AgentObservationReduction(
            registry: registry,
            disposition: .rejected(reason),
            effects: []
        )
    }

    static func commit(
        _ observation: AgentObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        changed: Bool,
        in registry: AgentPresenceIndex,
        extraEffects: [AgentMonitorEffect] = []
    ) -> AgentObservationReduction {
        var next = registry
        next.upsert(presence: presence, state: observationState)
        if changed {
            return applied(observation, registry: next, effects: extraEffects)
        }
        return ignore(observation, reason: .duplicate, in: registry)
    }
}
