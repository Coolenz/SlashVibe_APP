import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

extension AgentObservationReducer {
    static func reduceUserInput(
        _ observation: AgentObservation,
        turnID: TurnID,
        uiObs: UserInputActivityObservation,
        turn: Turn,
        observationState: SessionObservationState,
        presence: AgentPresence,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        let userInputID = UserInputID(turnID: turnID, kind: uiObs.kind, requestKey: uiObs.requestKey)
        let activityID = userInputID.activityID

        switch uiObs.update {
        case .requested(let requestObs):
            let request = buildRequest(
                from: requestObs, userInputID: userInputID, occurredAt: observation.occurredAt
            )
            if let existing = turn.activityLog.findUserInput(activityID: activityID) {
                guard existing.request.hasSameIdentity(as: request) else {
                    return reject(observation, reason: .userInputIdentityConflict(userInputID), in: registry)
                }
                let incoming = UserInputActivity(request: request)
                let merged = existing.merging(incoming)
                guard merged != existing else {
                    return ignore(observation, reason: .duplicate, in: registry)
                }
                return commitUserInput(
                    observation, activity: merged, turn: turn, observationState: observationState,
                    presence: presence, changed: true, clearStashedResolution: false,
                    stashedKey: userInputID, drain: [], in: registry
                )
            }
            var resolution: UserInputResolution?
            if let stashed = observationState.turnStates[turnID]?.resolutionsWaitingForRequest[userInputID] {
                resolution = stashed
            }
            let activity = UserInputActivity(request: request, resolution: resolution)
            return commitUserInput(
                observation, activity: activity, turn: turn, observationState: observationState,
                presence: presence, changed: true, clearStashedResolution: resolution != nil,
                stashedKey: userInputID, drain: [], in: registry
            )

        case .questionAnswers(let answersObs):
            // Async questions accumulate per question: answers come from the source's answer message (marker envelope) or from the island's successful submission
            // optimistic bookkeeping. The request must already exist (rollout order guarantees the question entry precedes the answer message);
            // sync questions do not accept this update (the whole-group submission semantics are carried by resolution).
            guard let existing = turn.activityLog.findUserInput(activityID: activityID) else {
                return ignore(observation, reason: .turnNotCurrent, in: registry)
            }
            guard case .question(let question) = existing.request,
                  case .assistantMessage = question.anchor else {
                return reject(
                    observation,
                    reason: .userInputIdentityConflict(userInputID),
                    in: registry
                )
            }
            var nextActivity = existing
            var answers: [QuestionID: String] = [:]
            for answer in answersObs.answers {
                let questionID = QuestionID(requestID: userInputID, questionKey: answer.questionKey)
                guard question.prompt.questions.contains(where: { $0.id == questionID }) else {
                    return reject(
                        observation,
                        reason: .userInputIdentityConflict(userInputID),
                        in: registry
                    )
                }
                answers[questionID] = answer.answer
            }
            let recorded = nextActivity.recordQuestionAnswers(answers, at: observation.occurredAt)
            guard recorded, nextActivity != existing else {
                return ignore(observation, reason: .duplicate, in: registry)
            }
            let becameResolved = existing.isPending && !nextActivity.isPending
            return commitUserInput(
                observation, activity: nextActivity, turn: turn, observationState: observationState,
                presence: presence, changed: true, clearStashedResolution: false,
                stashedKey: userInputID,
                drain: becameResolved ? [userInputID] : [],
                in: registry
            )

        case .resolved(let resolutionObs):
            let resolution = buildResolution(
                from: resolutionObs, kind: uiObs.kind, occurredAt: observation.occurredAt
            )
            if let existing = turn.activityLog.findUserInput(activityID: activityID) {
                if let existingResolution = existing.resolution {
                    if existingResolution == resolution {
                        return ignore(observation, reason: .duplicate, in: registry)
                    }
                    if case .approval(let existingDecision, _) = existingResolution,
                       case .approval(let newDecision, _) = resolution,
                       existingDecision != newDecision {
                        return reject(observation, reason: .approvalDecisionConflict(userInputID), in: registry)
                    }
                    return ignore(observation, reason: .duplicate, in: registry)
                }
                var log = turn.activityLog
                guard log.resolveUserInput(id: userInputID, resolution: resolution) else {
                    return ignore(observation, reason: .duplicate, in: registry)
                }
                var nextTurn = turn
                nextTurn.activityLog = log
                if case .working(let last) = nextTurn.state {
                    nextTurn.state = .working(lastActivityAt: max(last, observation.occurredAt))
                }
                var state = observationState
                state = advanceClock(observation, state: state)
                return commit(
                    observation,
                    presence: presence.replacingTurn(nextTurn),
                    observationState: state,
                    changed: true,
                    in: registry,
                    extraEffects: [.drainResponseRoutes(requestIDs: [userInputID])]
                )
            }
            var state = observationState
            guard var turnState = state.turnStates[turnID] else {
                return ignore(observation, reason: .turnNotCurrent, in: registry)
            }
            turnState.resolutionsWaitingForRequest[userInputID] = resolution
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
    }

    static func commitUserInput(
        _ observation: AgentObservation,
        activity: UserInputActivity,
        turn: Turn,
        observationState: SessionObservationState,
        presence: AgentPresence,
        changed: Bool,
        clearStashedResolution: Bool,
        stashedKey: UserInputID,
        drain: Set<UserInputID>,
        in registry: AgentPresenceIndex
    ) -> AgentObservationReduction {
        var log = turn.activityLog
        log.upsert(.userInput(activity))

        // The Permission→Tool hard reference is already in requestKey/toolActivityKey; here the Tool back-pointer is added.
        var toolLinkChanged = false
        if case .approval(let approval) = activity.request,
           approval.resolutionAuthority == .toolOrSource,
           approval.id.requestKey == approval.toolActivityKey {
            let toolID = TurnActivityID(turnID: activity.id.turnID, kind: .tool, activityKey: approval.toolActivityKey)
            if let tool = log.findTool(activityID: toolID), tool.approvalRequestID == nil {
                log.upsert(.tool(tool.withApprovalRequestID(activity.id)))
                toolLinkChanged = true
            }
        }

        var nextTurn = turn
        nextTurn.activityLog = log
        if case .working(let last) = nextTurn.state {
            nextTurn.state = .working(lastActivityAt: max(last, observation.occurredAt))
        }
        var state = observationState
        if clearStashedResolution {
            state.turnStates[turn.id]?.resolutionsWaitingForRequest.removeValue(forKey: stashedKey)
        }
        state = advanceClock(observation, state: state)
        var effects: [AgentMonitorEffect] = []
        if !drain.isEmpty { effects.append(.drainResponseRoutes(requestIDs: drain)) }
        return commit(
            observation,
            presence: presence.replacingTurn(nextTurn),
            observationState: state,
            changed: changed || toolLinkChanged,
            in: registry,
            extraEffects: effects
        )
    }

    // MARK: - UserInput construction

    static func buildRequest(
        from requestObs: UserInputRequestObservation,
        userInputID: UserInputID,
        occurredAt: Date
    ) -> UserInputRequest {
        switch requestObs {
        case .approval(let approvalObs):
            return .approval(
                ApprovalRequest(
                    id: userInputID,
                    requestedAt: occurredAt,
                    toolActivityKey: approvalObs.toolActivityKey,
                    responseCapability: approvalObs.responseCapability,
                    prompt: approvalObs.prompt,
                    resolutionAuthority: approvalObs.resolutionAuthority,
                    availablePersistence: approvalObs.availablePersistence
                )
            )
        case .question(let questionObs):
            return .question(
                QuestionRequest(
                    id: userInputID,
                    requestedAt: occurredAt,
                    anchor: questionObs.anchor,
                    responseCapability: questionObs.responseCapability,
                    prompt: buildQuestionPrompt(questionObs.prompt, requestID: userInputID)
                )
            )
        case .planApproval(let planObs):
            return .planApproval(
                PlanApprovalRequest(
                    id: userInputID,
                    requestedAt: occurredAt,
                    anchor: planObs.anchor,
                    responseCapability: planObs.responseCapability,
                    prompt: planObs.prompt,
                    responseOptions: planObs.responseOptions
                )
            )
        case .userAction(let actionObs):
            return .userAction(
                UserActionRequest(
                    id: userInputID,
                    requestedAt: occurredAt,
                    server: actionObs.server,
                    responseCapability: actionObs.responseCapability,
                    prompt: actionObs.prompt
                )
            )
        }
    }

    static func buildQuestionPrompt(
        _ obs: QuestionPromptObservation,
        requestID: UserInputID
    ) -> QuestionPrompt {
        QuestionPrompt(
            context: obs.context,
            questions: obs.questions.map { item in
                let questionID = QuestionID(requestID: requestID, questionKey: item.questionKey)
                return QuestionItem(
                    id: questionID,
                    header: item.header,
                    text: item.text,
                    answerMode: buildAnswerMode(item.answerMode, questionID: questionID)
                )
            }
        )
    }

    static func buildAnswerMode(
        _ obs: QuestionAnswerModeObservation,
        questionID: QuestionID
    ) -> QuestionAnswerMode {
        switch obs {
        case .freeText:
            return .freeText
        case .singleChoice(let options):
            return .singleChoice(options: options.map { buildOption($0, questionID: questionID) })
        case .multipleChoice(let options):
            return .multipleChoice(options: options.map { buildOption($0, questionID: questionID) })
        }
    }

    static func buildOption(
        _ obs: QuestionOptionObservation,
        questionID: QuestionID
    ) -> QuestionOption {
        QuestionOption(
            id: QuestionOptionID(questionID: questionID, optionKey: obs.optionKey),
            label: obs.label,
            description: obs.description,
            allowsFreeform: obs.allowsFreeform
        )
    }

    static func buildResolution(
        from resolutionObs: UserInputResolutionObservation,
        kind: UserInputKind,
        occurredAt: Date
    ) -> UserInputResolution {
        switch resolutionObs {
        case .approval(let decision):
            return .approval(decision: decision, at: occurredAt)
        case .questionAnswered:
            return .questionAnswered(at: occurredAt)
        case .userActionDismissed(let action):
            return .userActionDismissed(action: action, at: occurredAt)
        case .resolvedAtSource:
            return .resolvedAtSource(at: occurredAt)
        }
    }
}
