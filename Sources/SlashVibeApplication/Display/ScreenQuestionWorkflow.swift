import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Answer progress for a question on the Screen. A synchronous question is staged question by question and submitted as a whole group; an asynchronous question is submitted question by question.
/// The submit semantics are overwrite writes: the bitmap overwrites the current question's staged answer, then by position decides whether to advance or submit the whole group.
@MainActor
final class ScreenQuestionWorkflow {
    struct Submission {
        let cardID: String
        let request: QuestionRequest
        let value: QuestionSubmission
    }

    struct Mutation {
        let rebuildReason: String
        let message: String?
        let level: LogLevel
        let submission: Submission?
    }

    enum Result {
        /// Explicit failure: the device receives `0x28` result 0, and the simulated screen only logs.
        case rejected(String)
        /// The Other dictation round referenced by the submission is no longer available: the device receives `0x28` result 2 and stays on this question to dictate again.
        case staleDictationRound(String)
        case mutated(Mutation)
    }

    private struct Target {
        let cardID: String
        let presence: AgentPresence
        let request: QuestionRequest
    }

    private var progressByCardID: [String: ScreenQuestionProgress] = [:]

    var questionProgressByCardID: [String: ScreenQuestionProgress] { progressByCardID }

    func reset() {
        progressByCardID.removeAll(keepingCapacity: true)
    }

    /// After a request is answered or disappears, drop the corresponding progress; an asynchronous question also requires that the staged answer has not yet been observed by the source.
    func reconcile(with snapshot: AgentMonitorSnapshot) {
        progressByCardID = progressByCardID.filter { cardID, progress in
            progress.request.responseCapability == .writeBack
                && snapshot.presences.values.contains { presence in
                    presence.currentMainTurn != nil
                        && AgentMonitorDisplayProjection.cardID(for: presence.id) == cardID
                        && presence.inputInbox.nextQuestion == progress.request
                        && (progress.request.anchor.isBlocking
                            || !progress.stagedAnswers.keys.contains {
                                presence.inputInbox.questionAnswers[progress.request.id]?[$0] != nil
                            })
                }
        }
    }

    /// The currently published interaction; compared against the rendering snapshot reported by the device to identify stale actions.
    func currentInteraction(
        forTaskID taskID: UInt64,
        snapshot: AgentMonitorSnapshot,
        previousOrder: [String]
    ) -> TaskCardInteractionSnapshot? {
        let board = AgentMonitorDisplayProjection().makeTaskBoard(
            from: snapshot,
            previousOrder: previousOrder,
            questionProgressByCardID: progressByCardID
        )
        let matches = board.cards.filter {
            TaskCardInteractionIdentifiers.taskID(for: $0.id) == taskID
        }
        guard matches.count == 1 else { return nil }
        return matches[0].interaction
    }

    /// Submit the current question's selection. `selection` is the stable option ID; when Other is chosen, `dictationRound` retrieves the dictation text.
    func handleWaitingSelection(
        taskID: UInt64,
        waitingID: UInt64,
        selection: Set<UInt64>,
        dictationRound: UInt32?,
        renderedInteraction: TaskCardInteractionSnapshot,
        snapshot: AgentMonitorSnapshot,
        previousOrder: [String]
    ) -> Result {
        guard let target = target(
            forTaskID: taskID,
            renderedInteraction: renderedInteraction,
            snapshot: snapshot,
            previousOrder: previousOrder
        ) else {
            return .rejected("rejected Screen waiting option: rendered interaction is stale")
        }
        let existing = progressByCardID[target.cardID]
        guard existing?.request == nil || existing?.request == target.request else {
            return .rejected("rejected Screen waiting option: stale staged request")
        }
        guard existing?.submissionInFlight != true else {
            return .rejected("rejected Screen waiting option: submission awaiting observation")
        }
        guard renderedInteraction.kind == .waiting,
              renderedInteraction.waitingID == waitingID,
              let current = AgentMonitorDisplayProjection.answerableQuestion(
                  in: target.request,
                  inbox: target.presence.inputInbox,
                  cursor: existing?.cursor ?? 0,
                  cardID: target.cardID),
              current.waitingID == waitingID else {
            return .rejected("rejected Screen waiting option: no matching writable question")
        }
        let selectedOptions = current.options.filter { option in
            selection.contains(TaskCardInteractionIdentifiers.optionID(
                waitingID: current.waitingID, optionKey: option.id.optionKey))
        }
        guard selectedOptions.count == selection.count, !selectedOptions.isEmpty else {
            return .rejected("rejected Screen waiting option: unknown option")
        }
        let usesOther = selectedOptions.contains { $0.allowsFreeform }
        let freeformText: String?
        if usesOther {
            guard let round = dictationRound else {
                return .rejected("rejected Screen waiting option: Other requires a dictation round")
            }
            guard let staged = existing?.stagedAnswers[current.question.id],
                  staged.otherRound == round,
                  let text = Self.freeformText(of: staged.answer) else {
                return .staleDictationRound("rejected Screen waiting option: dictation round is stale")
            }
            freeformText = text
        } else {
            guard dictationRound == nil else {
                return .rejected("rejected Screen waiting option: dictation round without Other")
            }
            freeformText = nil
        }
        guard let answer = Self.answer(
            for: current, selectedOptions: selectedOptions, freeformText: freeformText) else {
            return .rejected("rejected Screen waiting option: invalid answer")
        }

        var progress = existing ?? ScreenQuestionProgress(
            request: target.request, cursor: 0, stagedAnswers: [:], draftShown: nil)
        progress.stagedAnswers[current.question.id] = ScreenQuestionProgress.StagedAnswer(
            answer: answer,
            otherRound: usesOther ? dictationRound : nil)
        if target.request.anchor.isBlocking,
           current.index < target.request.prompt.questions.count - 1 {
            moveCursor(
                to: current.index + 1, in: &progress,
                inbox: target.presence.inputInbox, cardID: target.cardID)
            progressByCardID[target.cardID] = progress
            return .mutated(Mutation(
                rebuildReason: "screen-question-next",
                message: "staged Screen waiting option; advancing to next question",
                level: .info,
                submission: nil))
        }
        guard let submission = Self.submission(for: progress) else {
            return .rejected("rejected Screen waiting option: incomplete submission")
        }
        progress.submissionInFlight = true
        progressByCardID[target.cardID] = progress
        return .mutated(Mutation(
            rebuildReason: "screen-question-submit",
            message: nil,
            level: .info,
            submission: Submission(cardID: target.cardID, request: target.request, value: submission)))
    }

    /// Go back to the previous modifiable question; the answer is kept as a draft and sent down with field 8.
    func handlePreviousQuestion(
        taskID: UInt64,
        waitingID: UInt64,
        renderedInteraction: TaskCardInteractionSnapshot,
        snapshot: AgentMonitorSnapshot,
        previousOrder: [String]
    ) -> Result {
        guard let target = target(
            forTaskID: taskID,
            renderedInteraction: renderedInteraction,
            snapshot: snapshot,
            previousOrder: previousOrder
        ) else {
            return .rejected("rejected Screen question back: rendered interaction is stale")
        }
        guard target.request.anchor.isBlocking,
              var progress = progressByCardID[target.cardID],
              progress.request == target.request,
              progress.cursor > 0,
              !progress.submissionInFlight,
              renderedInteraction.kind == .waiting,
              renderedInteraction.waitingID == waitingID,
              renderedInteraction.waiting?.allowsPreviousQuestion == true else {
            return .rejected("rejected Screen question back: no previous question")
        }
        moveCursor(
            to: progress.cursor - 1, in: &progress,
            inbox: target.presence.inputInbox, cardID: target.cardID)
        progressByCardID[target.cardID] = progress
        return .mutated(Mutation(
            rebuildReason: "screen-question-back",
            message: "returned to previous Screen question",
            level: .info,
            submission: nil))
    }

    /// Upstream submission failed: keep the whole group's draft and cursor, and allow a retry.
    func releaseSubmission(cardID: String, request: QuestionRequest) -> Bool {
        guard progressByCardID[cardID]?.request == request else { return false }
        progressByCardID[cardID]?.submissionInFlight = false
        return true
    }

    /// Record the current question's Other dictation result, taken by round at submission time; returns false when the target is no longer the current question.
    @discardableResult
    func stageOtherDictation(
        taskID: UInt64,
        waitingID: UInt64,
        optionID: UInt64,
        round: UInt32,
        text: String,
        snapshot: AgentMonitorSnapshot
    ) -> Bool {
        guard let target = presenceTarget(forTaskID: taskID, in: snapshot),
              let current = AgentMonitorDisplayProjection.answerableQuestion(
                  in: target.request,
                  inbox: target.presence.inputInbox,
                  cursor: progressByCardID[target.cardID]?.cursor ?? 0,
                  cardID: target.cardID),
              current.waitingID == waitingID,
              let option = current.options.first(where: {
                  $0.allowsFreeform
                      && TaskCardInteractionIdentifiers.optionID(
                          waitingID: waitingID, optionKey: $0.id.optionKey) == optionID
              }) else { return false }
        var progress = progressByCardID[target.cardID] ?? ScreenQuestionProgress(
            request: target.request, cursor: 0, stagedAnswers: [:], draftShown: nil)
        let existing = progress.stagedAnswers[current.question.id]
        let value: QuestionAnswerValue
        switch current.question.answerMode {
        case .singleChoice:
            value = .singleChoice(optionID: option.id, freeformText: text)
        case .multipleChoice:
            var selected: Set<QuestionOptionID> = []
            if case .multipleChoice(let ids, _)? = existing?.answer.value {
                selected = ids
            }
            value = .multipleChoice(optionIDs: selected.union([option.id]), freeformText: text)
        case .freeText:
            return false
        }
        guard let answer = try? QuestionAnswer(question: current.question, value: value) else {
            return false
        }
        progress.stagedAnswers[current.question.id] = ScreenQuestionProgress.StagedAnswer(
            answer: answer, otherRound: round)
        progressByCardID[target.cardID] = progress
        return true
    }

    // MARK: - Internal

    private func target(
        forTaskID taskID: UInt64,
        renderedInteraction: TaskCardInteractionSnapshot,
        snapshot: AgentMonitorSnapshot,
        previousOrder: [String]
    ) -> Target? {
        guard let target = presenceTarget(forTaskID: taskID, in: snapshot) else { return nil }
        guard currentInteraction(
            forTaskID: taskID, snapshot: snapshot, previousOrder: previousOrder
        ) == renderedInteraction else { return nil }
        return target
    }

    private func presenceTarget(forTaskID taskID: UInt64, in snapshot: AgentMonitorSnapshot) -> Target? {
        let matches = snapshot.presences.values.compactMap { presence -> Target? in
            guard presence.currentMainTurn != nil else { return nil }
            let cardID = AgentMonitorDisplayProjection.cardID(for: presence.id)
            guard TaskCardInteractionIdentifiers.taskID(for: cardID) == taskID,
                  let request = presence.inputInbox.nextQuestion,
                  request.responseCapability == .writeBack else { return nil }
            return Target(cardID: cardID, presence: presence, request: request)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private func moveCursor(
        to index: Int,
        in progress: inout ScreenQuestionProgress,
        inbox: UserInputInbox,
        cardID: String
    ) {
        guard progress.request.prompt.questions.indices.contains(index) else { return }
        progress.cursor = index
        let question = progress.request.prompt.questions[index]
        progress.draftShown = Self.draft(
            for: progress.stagedAnswers[question.id],
            waitingID: TaskCardInteractionIdentifiers.waitingID(
                taskID: cardID,
                requestID: progress.request.id.requestKey,
                question: question.id.questionKey))
    }

    private static func submission(
        for progress: ScreenQuestionProgress
    ) -> QuestionSubmission? {
        let answers = progress.request.prompt.questions.compactMap {
            progress.stagedAnswers[$0.id]?.answer
        }
        return try? QuestionSubmission(request: progress.request, answers: answers)
    }

    private static func answer(
        for current: AgentMonitorDisplayProjection.ScreenAnswerableQuestion,
        selectedOptions: [QuestionOption],
        freeformText: String?
    ) -> QuestionAnswer? {
        let value: QuestionAnswerValue
        switch current.question.answerMode {
        case .singleChoice:
            guard selectedOptions.count == 1 else { return nil }
            value = .singleChoice(optionID: selectedOptions[0].id, freeformText: freeformText)
        case .multipleChoice:
            value = .multipleChoice(
                optionIDs: Set(selectedOptions.map(\.id)), freeformText: freeformText)
        case .freeText:
            return nil
        }
        return try? QuestionAnswer(question: current.question, value: value)
    }

    private static func freeformText(of answer: QuestionAnswer) -> String? {
        switch answer.value {
        case .singleChoice(_, let text), .multipleChoice(_, let text): return text
        case .text: return nil
        }
    }

    private static func draft(
        for staged: ScreenQuestionProgress.StagedAnswer?,
        waitingID: UInt64
    ) -> TaskCardWaitingDraft? {
        guard let staged else { return nil }
        let selectedIDs: [QuestionOptionID]
        let freeformText: String?
        switch staged.answer.value {
        case .text:
            return nil
        case .singleChoice(let optionID, let text):
            selectedIDs = [optionID]
            freeformText = text
        case .multipleChoice(let optionIDs, let text):
            selectedIDs = Array(optionIDs)
            freeformText = text
        }
        let ids = Set(selectedIDs.map {
            TaskCardInteractionIdentifiers.optionID(waitingID: waitingID, optionKey: $0.optionKey)
        })
        let other = freeformText.flatMap { text in
            staged.otherRound.map { TaskCardOtherDraft(round: $0, text: text) }
        }
        guard !ids.isEmpty else { return nil }
        return TaskCardWaitingDraft(selectedOptionIDs: ids, other: other)
    }
}
