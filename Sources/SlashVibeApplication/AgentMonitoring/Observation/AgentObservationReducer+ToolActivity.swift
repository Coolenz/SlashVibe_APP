import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

extension AgentObservationReducer {
    // MARK: - Activity-level observations

    static func reduceActivity(
        _ observation: AgentObservation,
        turnKey: String,
        activityObs: TurnActivityObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let turnID = TurnID(sessionID: observation.sessionID, turnKey: turnKey)

        guard let turn = presence.turns[turnID] else {
            return ignore(observation, reason: .turnNotCurrent, in: registry)
        }

        let isTerminalTurn = turn.state.isTerminal
        let activityID = activityID(for: activityObs, turnID: turnID)
        let existsInLog = turn.activityLog.contains(activityID: activityID)
        let isTerminalUpdate = activityObs.isTerminalUpdate

        if isTerminalTurn {
            if isTerminalUpdate && !existsInLog {
                return ignore(observation, reason: .activityStartMissing, in: registry)
            }
            // Late terminal activity fills in history (design/reduction.md "A4 General reduction invariants"): when the turn is terminal,
            // a late .ended / .failed of an existing tool is let through, for the merge rules to handle (for example,
            // the .aborted placeholder produced by force-close is refined by the real terminal state). A new activity
            // start and late updates of userInput are still rejected — UserInput has already been terminated by the terminalizer
            // as resolvedAtSource.
            if case .tool = activityObs, isTerminalUpdate, existsInLog {
                // fall through to reduceTool
            } else {
                return ignore(observation, reason: .turnAlreadyTerminal, in: registry)
            }
        }

        switch activityObs {
        case .tool(let toolObs):
            return reduceTool(
                observation, turnID: turnID, toolObs: toolObs,
                turn: turn, observationState: observationState,
                presence: presence, in: registry
            )
        case .userInput(let uiObs):
            return reduceUserInput(
                observation, turnID: turnID, uiObs: uiObs,
                turn: turn, observationState: observationState,
                presence: presence, in: registry
            )
        }
    }

    static func reduceTool(
        _ observation: AgentObservation,
        turnID: TurnID,
        toolObs: ToolActivityObservation,
        turn: Turn,
        observationState: SessionObservationState,
        presence: AgentPresence,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let activityID = TurnActivityID(turnID: turnID, kind: .tool, activityKey: toolObs.activityKey)
        // Permission→Tool: requestKey == tool activityKey. Source-resolve only when the Tool is *terminal* and a
        // pending Approval already exists; Pre/started never declares approved and writes no tombstone.
        let linkedApprovalID = UserInputID(
            turnID: turnID, kind: .approval, requestKey: toolObs.activityKey
        )

        switch toolObs.update {
        case .started(let operation):
            if let existing = turn.activityLog.findTool(activityID: activityID) {
                guard existing.operation == operation else {
                    return reject(observation, reason: .activityIdentityConflict(activityID), in: registry)
                }
                return commitTool(
                    observation, tool: existing, turn: turn, observationState: observationState,
                    presence: presence, changed: false, clearStashedTerminal: false,
                    stashedKey: activityID, resolveLinkedApprovalIfTerminal: false,
                    linkedApprovalID: linkedApprovalID, in: registry
                )
            }
            let stashed = observationState.turnStates[turnID]?.terminalsWaitingForStart[activityID]
            let state: ExecutionActivityState = stashed ?? .running
            let existingApproval = turn.activityLog.findUserInput(
                activityID: linkedApprovalID.activityID
            )
            let approvalRequestID: UserInputID? = (existingApproval?.request.kind == .approval)
                ? linkedApprovalID : nil
            let tool = ToolActivity(
                id: activityID, startedAt: observation.occurredAt,
                operation: operation, approvalRequestID: approvalRequestID, state: state
            )
            // Only when started carries an already stashed terminal does the commit resolve the approval.
            let shouldResolve: Bool = {
                guard let stashed else { return false }
                if case .running = stashed { return false }
                return true
            }()
            return commitTool(
                observation, tool: tool, turn: turn, observationState: observationState,
                presence: presence, changed: true, clearStashedTerminal: true,
                stashedKey: activityID, resolveLinkedApprovalIfTerminal: shouldResolve,
                linkedApprovalID: linkedApprovalID, in: registry
            )

        case .ended:
            return applyToolTerminal(
                observation, activityID: activityID, turn: turn,
                terminal: .ended(at: observation.occurredAt),
                linkedApprovalID: linkedApprovalID,
                observationState: observationState, presence: presence,
                in: registry
            )

        case .failed(let text):
            return applyToolTerminal(
                observation, activityID: activityID, turn: turn,
                terminal: .failed(at: observation.occurredAt, summary: text),
                linkedApprovalID: linkedApprovalID,
                observationState: observationState, presence: presence,
                in: registry
            )
        }
    }

    static func applyToolTerminal(
        _ observation: AgentObservation,
        activityID: TurnActivityID,
        turn: Turn,
        terminal: ExecutionActivityState,
        linkedApprovalID: UserInputID,
        observationState: SessionObservationState,
        presence: AgentPresence,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        if let existing = turn.activityLog.findTool(activityID: activityID) {
            let merged = existing.state.merging(terminal)
            guard merged != existing.state else {
                return ignore(observation, reason: .duplicate, in: registry)
            }
            let tool = existing.withState(merged)
            return commitTool(
                observation, tool: tool, turn: turn, observationState: observationState,
                presence: presence, changed: true, clearStashedTerminal: false,
                stashedKey: activityID, resolveLinkedApprovalIfTerminal: true,
                linkedApprovalID: linkedApprovalID, in: registry
            )
        }
        return stashTerminal(
            observation, activityID: activityID, terminal: terminal,
            turnID: turn.id, observationState: observationState, presence: presence,
            in: registry
        )
    }

    static func commitTool(
        _ observation: AgentObservation,
        tool: ToolActivity,
        turn: Turn,
        observationState: SessionObservationState,
        presence: AgentPresence,
        changed: Bool,
        clearStashedTerminal: Bool,
        stashedKey: TurnActivityID,
        resolveLinkedApprovalIfTerminal: Bool,
        linkedApprovalID: UserInputID,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        var log = turn.activityLog
        log.upsert(.tool(tool))

        // Mark resolvedAtSource only when this commit corresponds to a Tool terminal (or started merged a terminal that arrived first) and
        // the Approval already exists and is still pending.
        // Writing a resolution tombstone is forbidden when the Approval has not yet appeared (Codex: Pre earlier than a still-blocking Perm).
        var drainIDs: Set<UserInputID> = []
        if resolveLinkedApprovalIfTerminal,
           let input = log.findUserInput(activityID: linkedApprovalID.activityID),
           case .approval(let approval) = input.request,
           approval.resolutionAuthority == .toolOrSource {
            if log.resolveUserInput(
                id: linkedApprovalID,
                resolution: .resolvedAtSource(at: observation.occurredAt)
            ) {
                drainIDs.insert(linkedApprovalID)
            }
        }

        var nextTurn = turn
        nextTurn.activityLog = log
        if case .working(let last) = nextTurn.state {
            nextTurn.state = .working(lastActivityAt: max(last, observation.occurredAt))
        }
        var state = observationState
        if clearStashedTerminal {
            state.turnStates[turn.id]?.terminalsWaitingForStart.removeValue(forKey: stashedKey)
        }
        state = advanceClock(observation, state: state)

        var effects: [AgentMonitorEffect] = []
        if !drainIDs.isEmpty { effects.append(.drainResponseRoutes(requestIDs: drainIDs)) }

        return commit(
            observation,
            presence: presence.replacingTurn(nextTurn),
            observationState: state,
            changed: changed || !drainIDs.isEmpty,
            in: registry,
            extraEffects: effects
        )
    }

    static func stashTerminal(
        _ observation: AgentObservation,
        activityID: TurnActivityID,
        terminal: ExecutionActivityState,
        turnID: TurnID,
        observationState: SessionObservationState,
        presence: AgentPresence,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        var state = observationState
        guard var turnState = state.turnStates[turnID] else {
            return ignore(observation, reason: .turnNotCurrent, in: registry)
        }
        turnState.terminalsWaitingForStart[activityID] = terminal
        state.turnStates[turnID] = turnState
        state = advanceClock(observation, state: state)
        return commit(
            observation,
            presence: presence,
            observationState: state,
            changed: true,
            in: registry
        )
    }

    // MARK: - Activity ID extraction

    static func activityID(
        for activityObs: TurnActivityObservation,
        turnID: TurnID
    ) -> TurnActivityID {
        switch activityObs {
        case .tool(let toolObs):
            return TurnActivityID(turnID: turnID, kind: .tool, activityKey: toolObs.activityKey)
        case .userInput(let uiObs):
            return UserInputID(turnID: turnID, kind: uiObs.kind, requestKey: uiObs.requestKey).activityID
        }
    }
}
