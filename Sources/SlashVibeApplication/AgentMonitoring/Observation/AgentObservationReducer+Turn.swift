import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

extension AgentObservationReducer {
    // MARK: - Turn-level observations

    static func reduceTurn(
        _ observation: AgentObservation,
        turnKey: String,
        parentTurnKey: String?,
        turnObs: TurnObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let turnID = TurnID(sessionID: observation.sessionID, turnKey: turnKey)

        switch turnObs {
        case .started(let startObs):
            return startTurn(
                observation,
                turnID: turnID,
                parentTurnKey: parentTurnKey,
                startObs: startObs,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .progress(let progressObs):
            return mergeProgress(
                observation,
                turnID: turnID,
                progressObs: progressObs,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .completed(let completionObs):
            return endTurn(
                observation,
                turnID: turnID,
                completionObs: completionObs,
                outcome: .completed,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .failed(let completionObs):
            return endTurn(
                observation,
                turnID: turnID,
                completionObs: completionObs,
                outcome: .failed,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .aborted(let completionObs):
            return endTurn(
                observation,
                turnID: turnID,
                completionObs: completionObs,
                outcome: .aborted,
                presence: presence,
                observationState: observationState,
                in: registry
            )

        case .todoList(let todoObs):
            return mergeTodoList(
                observation,
                turnID: turnID,
                todoObs: todoObs,
                presence: presence,
                observationState: observationState,
                in: registry
            )
        }
    }

    /// Handle turn started:
    /// - The same turn already exists → fill in taskPrompt / role (duplicate started)
    /// - New main turn → replace the old main turn (removeCompletion effect), subagent turns are kept
    /// - New subagent turn → create a spawn record in the parent turn's activityLog (side effect), then create the subagent turn
    static func startTurn(
        _ observation: AgentObservation,
        turnID: TurnID,
        parentTurnKey: String?,
        startObs: TurnStartObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let priority = ObservationPriority(
            occurredAt: observation.occurredAt,
            evidence: observation.evidence
        )

        // The same turn already exists → fill in taskPrompt / role
        if let existing = presence.turns[turnID] {
            var turn = existing
            var nextPresence = presence
            var changed = false
            if let prompt = startObs.taskPrompt, turn.taskPrompt == nil {
                turn.taskPrompt = prompt
                if !turn.isSubagent {
                    nextPresence = nextPresence.recordingMainPrompt(
                        turnID: turnID,
                        text: prompt,
                        occurredAt: turn.startedAt
                    )
                }
                changed = true
            }
            if let role = startObs.role, turn.role == nil {
                turn.role = role
                changed = true
            }
            var state = observationState
            state.turnStates[turnID]?.taskPromptPriority = priority
            state = advanceClock(observation, state: state)
            return commit(
                observation,
                presence: nextPresence.replacingTurn(turn),
                observationState: state,
                changed: changed,
                in: registry
            )
        }

        var effects: [AgentMonitorEffect] = []
        var nextPresence = presence
        var state = observationState

        let parentTurnID: TurnID? = parentTurnKey.map {
            TurnID(sessionID: observation.sessionID, turnKey: $0)
        }
        let spawnedByActivityID: TurnActivityID? = parentTurnID.map {
            TurnActivityID(turnID: $0, kind: .subagent, activityKey: turnID.turnKey)
        }

        if parentTurnKey == nil {
            // New main turn: replace the old main turn (removeCompletion is let through by the display gate according to the display before/after), subagent turns are kept.
            if let oldMain = presence.currentMainTurn {
                effects.append(.removeCompletion(turnID: oldMain.id))
                nextPresence.turns.removeValue(forKey: oldMain.id)
                state.turnStates.removeValue(forKey: oldMain.id)
            }
        } else {
            // New subagent turn: create a spawn record in the parent turn's activityLog (side effect)
            let subagentID = SubagentID(
                sessionID: observation.sessionID,
                productSubagentID: turnID.turnKey
            )
            let spawnRecord = SubagentActivity(
                id: spawnedByActivityID!,
                subagentID: subagentID,
                spawnedTurnID: turnID,
                startedAt: observation.occurredAt
            )

            if let parentTurn = nextPresence.turns[parentTurnID!] {
                var parentLog = parentTurn.activityLog
                parentLog.upsert(.subagent(spawnRecord))
                var updatedParent = parentTurn
                updatedParent.activityLog = parentLog
                if case .working(let last) = updatedParent.state {
                    updatedParent.state = .working(lastActivityAt: max(last, observation.occurredAt))
                }
                nextPresence = nextPresence.replacingTurn(updatedParent)
            }
            // When the parent turn does not exist, still create the subagent turn (orphan); spawnedByActivityID is always kept as an association record
        }

        let newTurn = Turn(
            id: turnID,
            parentTurnID: parentTurnID,
            spawnedByActivityID: spawnedByActivityID,
            startedAt: observation.occurredAt,
            executor: observation.executor,
            // A persisted replay cannot carry the hook ancestry. Mark the turn's process as unknown only
            // when the record predates this observation by more than a live tailing delay; a transcript
            // line written by a running agent is not a replay. Status reports ready until newer evidence.
            executorUnverifiedAt: Self.replayedWithoutExecutorAt(observation),
            taskPrompt: startObs.taskPrompt,
            role: startObs.role,
            progress: nil,
            activityLog: nil,
            state: .working(lastActivityAt: observation.occurredAt)
        )

        nextPresence.turns[turnID] = newTurn
        if parentTurnID == nil, let prompt = startObs.taskPrompt {
            nextPresence = nextPresence.recordingMainPrompt(
                turnID: turnID,
                text: prompt,
                occurredAt: newTurn.startedAt
            )
        }
        state.turnStates[turnID] = TurnObservationState(
            turnID: turnID,
            taskPromptPriority: priority
        )
        state = advanceClock(observation, state: state)

        var next = registry
        next.upsert(presence: nextPresence, state: state)
        return applied(observation, registry: next, effects: effects)
    }

    /// Startup replay reads a turn start written before the app started; live tailing reads a line the
    /// running agent just wrote. The read delay separates them: a live line is observed within the tail
    /// cadence, while a replayed line's timestamp is older than this observation by much more.
    private static let replayObservationGap: TimeInterval = 10

    static func replayedWithoutExecutorAt(_ observation: AgentObservation) -> Date? {
        guard observation.evidence == .persistedRecord,
              observation.executor == nil,
              observation.observedAt.timeIntervalSince(observation.occurredAt) >= replayObservationGap
        else { return nil }
        return observation.observedAt
    }

    static func mergeProgress(
        _ observation: AgentObservation,
        turnID: TurnID,
        progressObs: TurnProgressObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        guard let turn = presence.turns[turnID] else {
            return ignore(observation, reason: .turnNotCurrent, in: registry)
        }
        guard !turn.state.isTerminal else {
            return ignore(observation, reason: .turnAlreadyTerminal, in: registry)
        }

        let newProgress = TurnProgress(text: progressObs.text, occurredAt: observation.occurredAt)
        let newPriority = ObservationPriority(
            occurredAt: observation.occurredAt,
            evidence: observation.evidence
        )

        if let existing = turn.progress {
            if existing.text == newProgress.text {
                return ignore(observation, reason: .duplicate, in: registry)
            }
            if let existingPriority = observationState.turnStates[turnID]?.progressPriority {
                if newPriority.occurredAt == existingPriority.occurredAt
                    && newPriority.evidence == existingPriority.evidence {
                    return reject(observation, reason: .samePriorityContentConflict, in: registry)
                }
                guard newPriority.isHigher(than: existingPriority) else {
                    return ignore(observation, reason: .stale, in: registry)
                }
            }
        }

        var nextTurn = turn
        nextTurn.progress = newProgress
        var state = observationState
        state.turnStates[turnID]?.progressPriority = newPriority
        state = advanceClock(observation, state: state)
        return commit(
            observation,
            presence: presence.replacingTurn(nextTurn),
            observationState: state,
            changed: true,
            in: registry
        )
    }

    /// Reduce a task list snapshot:
    /// - Do not create an implicit Turn when there is no current Turn (a list is not an activity signal).
    /// - Within the same turn, a snapshot with a newer occurredAt replaces the old list as a whole; an older one is ignored.
    /// - Empty items clear the list; the ordering constraint is recorded on `todoListPriority`,
    ///   and still holds after clearing (decoupled from whether a list is currently held).
    /// - A terminal Turn only accepts late snapshot fills within `startedAt...endedAt`,
    ///   and never becomes working again; those later than `endedAt` are ignored.
    static func mergeTodoList(
        _ observation: AgentObservation,
        turnID: TurnID,
        todoObs: TodoListObservation,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        guard let turn = presence.turns[turnID] else {
            return ignore(observation, reason: .turnNotCurrent, in: registry)
        }

        if turn.state.isTerminal {
            if let terminal = terminalEndedAt(of: turn.state), observation.occurredAt > terminal {
                return ignore(observation, reason: .stale, in: registry)
            }
        }

        let newPriority = ObservationPriority(
            occurredAt: observation.occurredAt,
            evidence: observation.evidence
        )

        if let existingPriority = observationState.turnStates[turnID]?.todoListPriority {
            if existingPriority == newPriority {
                let existingItems = turn.todoList?.items ?? []
                let identical = existingItems.elementsEqual(
                    todoObs.items,
                    by: { $0.content == $1.content && $0.status == $1.status }
                )
                return identical
                    ? ignore(observation, reason: .duplicate, in: registry)
                    : reject(observation, reason: .samePriorityContentConflict, in: registry)
            }
            guard newPriority.isHigher(than: existingPriority) else {
                return ignore(observation, reason: .stale, in: registry)
            }
        }

        var nextTurn = turn
        if todoObs.items.isEmpty {
            nextTurn.todoList = nil
        } else {
            nextTurn.todoList = TodoList(
                summary: todoObs.summary,
                items: todoObs.items.map { TodoItem(content: $0.content, status: $0.status) },
                occurredAt: observation.occurredAt
            )
        }
        var state = observationState
        state.turnStates[turnID]?.todoListPriority = newPriority
        state = advanceClock(observation, state: state)
        return commit(
            observation,
            presence: presence.replacingTurn(nextTurn),
            observationState: state,
            changed: true,
            in: registry
        )
    }

    /// The endedAt of a terminal Turn, used to judge the late window; returns nil for a working Turn.
    static func terminalEndedAt(of state: TurnState) -> Date? {
        switch state {
        case .working: return nil
        case .completed(let completion), .failed(let completion), .aborted(let completion):
            return completion.endedAt
        }
    }

    /// Shared turn terminalization core (see `TurnTerminationReducer`).
    static func endTurn(
        _ observation: AgentObservation,
        turnID: TurnID,
        completionObs: TurnCompletionObservation,
        outcome: TurnTerminationReducer.Outcome,
        presence: AgentPresence,
        observationState: SessionObservationState,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        guard let turn = presence.turns[turnID] else {
            return ignore(observation, reason: .turnNotCurrent, in: registry)
        }

        // Abort re-judgment: the Turn is already completed (hook Stop arrived first, direct), and the rollout
        // turn_aborted (persisted) arrived later → allow completed → aborted. This is an abort-specific
        // exception where persisted beats direct; other terminal conflicts are all ignored.
        if turn.state.isTerminal {
            guard case .completed(let existing) = turn.state,
                  outcome == .aborted,
                  observation.evidence == .persistedRecord,
                  observation.occurredAt >= existing.endedAt else {
                return ignore(observation, reason: .duplicate, in: registry)
            }

            let completion = TurnCompletion(
                text: completionObs.text,
                endedAt: observation.occurredAt
            )
            var nextTurn = turn
            nextTurn.state = .aborted(completion)

            // When re-judging completed → aborted, also force-close running tools (same structure as the
            // terminalizer): .completed does not force-close, but once re-judged to .aborted
            // the semantics have changed, and running tools should be marked interrupted along with the turn.
            var rejudgeLog = nextTurn.activityLog
            rejudgeLog.forceCloseRunningTools(at: observation.occurredAt)
            // `.completed` deliberately keeps plan approvals pending (the user may not have handled them);
            // once the turn is re-judged to aborted, they can no longer be handled and must be resolved here.
            var drained: Set<UserInputID> = []
            for request in rejudgeLog.inputInbox.requests {
                if rejudgeLog.resolveUserInput(
                    id: request.id,
                    resolution: .resolvedAtSource(at: observation.occurredAt)
                ) {
                    drained.insert(request.id)
                }
            }
            nextTurn.activityLog = rejudgeLog

            var state = observationState
            state.turnStates[turnID]?.terminalPriority = ObservationPriority(
                occurredAt: observation.occurredAt,
                evidence: observation.evidence
            )
            state = advanceClock(observation, state: state)

            let nextPresence = presence.replacingTurn(nextTurn)

            // Re-judgment only does a **content replacement** of the completion card (Done → Interrupted), and produces no
            // removeCompletion. Ordinary UserInput was resolved at completed; only plan approvals were kept, and
            // they were drained above.
            // Whether the completion notification is let through is decided by the display gate (a re-judgment during hiding is not news).
            var effects: [AgentMonitorEffect] = []
            if nextTurn.parentTurnID == nil {
                effects.append(.upsertCompletion(presence: nextPresence))
            }
            if !drained.isEmpty {
                effects.append(.drainResponseRoutes(requestIDs: drained))
            }

            return commit(
                observation,
                presence: nextPresence,
                observationState: state,
                changed: true,
                in: registry,
                extraEffects: effects
            )
        }

        guard let result = TurnTerminationReducer.terminalize(
            turnID: turnID,
            outcome: outcome,
            completionText: completionObs.text,
            endedAt: observation.occurredAt,
            priority: ObservationPriority(
                occurredAt: observation.occurredAt,
                evidence: observation.evidence
            ),
            presence: presence,
            observationState: observationState
        ) else {
            return ignore(observation, reason: .duplicate, in: registry)
        }

        var state = result.observationState
        state = advanceClock(observation, state: state)
        let nextPresence = result.presence

        // Only a main-turn terminal upserts the completion card; a subagent-turn terminal does not pop a card by itself.
        // Whether the completion notification is let through is decided by the display gate (a completion during hiding is not news).
        var effects: [AgentMonitorEffect] = []
        if !result.drainedRequestIDs.isEmpty {
            effects.append(.drainResponseRoutes(requestIDs: result.drainedRequestIDs))
        }
        if turn.parentTurnID == nil {
            effects.append(.upsertCompletion(presence: nextPresence))
        }

        return commit(
            observation,
            presence: nextPresence,
            observationState: state,
            changed: true,
            in: registry,
            extraEffects: effects
        )
    }
}
