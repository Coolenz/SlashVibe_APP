import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// The interaction part of a task card: which questions a card shows, their options, and when the user is handed off to the Mac
/// (design/reduction.md "Requests").
extension AgentMonitorDisplayProjection {

    /// The option key that asks for the previous question of a card.
    static let screenBackOptionKey = "screen-question-back"

    static func interaction(
        for presence: AgentPresence,
        questionProgress: ScreenQuestionProgress?
    ) -> TaskCardInteractionSnapshot? {
        let cardID = cardID(for: presence.id)
        if let plan = presence.inputInbox.pendingPlanApprovals.first {
            return hostInteraction(
                cardID: cardID,
                requestID: plan.id.requestKey,
                question: "Plan complete. Review and approve on Mac."
            )
        }
        if let approval = presence.inputInbox.pendingApprovals.first {
            return hostInteraction(
                cardID: cardID,
                requestID: approval.id.requestKey,
                question: approval.prompt.reason ?? "Review this approval on Mac."
            )
        }
        if let request = presence.inputInbox.nextQuestion,
           let question = firstUnansweredQuestion(in: request, inbox: presence.inputInbox) {
        // A synchronous question group is projected as answerable only if the whole group can be answered on the Screen; if any one cannot, the whole group is opened on the Mac.
            let progress = questionProgress?.request == request ? questionProgress : nil
            if screenChoiceQuestions(in: request, inbox: presence.inputInbox) != nil,
               let current = answerableQuestion(
                   in: request, inbox: presence.inputInbox,
                   cursor: progress?.cursor ?? 0, cardID: cardID) {
                return waitingInteraction(
                    for: request, cardID: cardID, current: current, draft: progress?.draftShown)
            }
            return hostInteraction(
                cardID: cardID,
                requestID: request.id.requestKey,
                question: question.text,
                questionType: questionType(of: question)
            )
        }
        if presence.jumpAnchor != nil {
            return hostInteraction(
                cardID: cardID,
                requestID: presence.id.productSessionID,
                question: "Open this session on Mac."
            )
        }
        return nil
    }

    static func questionType(of question: QuestionItem) -> TaskCardQuestionType {
        if case .freeText = question.answerMode { return .freeText }
        return .openOnMac
    }

    /// A question that can be answered on the Screen: a synchronous question is taken by cursor, and for an asynchronous question the next unanswered one is taken.
    struct ScreenAnswerableQuestion {
        let index: Int
        let question: QuestionItem
        let options: [QuestionOption]
        let waitingID: UInt64
    }

    static func answerableQuestion(
        in request: QuestionRequest,
        inbox: UserInputInbox,
        cursor: Int,
        cardID: String
    ) -> ScreenAnswerableQuestion? {
        guard request.responseCapability == .writeBack else { return nil }
        let index: Int
        if request.anchor.isBlocking {
            index = cursor
        } else {
            guard let question = firstUnansweredQuestion(in: request, inbox: inbox),
                  let position = request.prompt.questions.firstIndex(where: { $0.id == question.id })
            else { return nil }
            index = position
        }
        guard request.prompt.questions.indices.contains(index) else { return nil }
        let question = request.prompt.questions[index]
        guard let options = answerOptions(for: question) else { return nil }
        return ScreenAnswerableQuestion(
            index: index,
            question: question,
            options: options,
            waitingID: TaskCardInteractionIdentifiers.waitingID(
                taskID: cardID,
                requestID: request.id.requestKey,
                question: question.id.questionKey
            )
        )
    }

    /// Answer options for a question on the Screen: single or multiple choice, 1 to 6 items (Other takes one); other question types cannot be answered.
    /// The upper limit matches the option count of field 8.
    static func answerOptions(for question: QuestionItem) -> [QuestionOption]? {
        switch question.answerMode {
        case .freeText:
            return nil
        case .singleChoice(let options), .multipleChoice(let options):
            guard (1...6).contains(options.count) else { return nil }
            return options
        }
    }

    static func screenChoiceQuestions(
        in request: QuestionRequest,
        inbox: UserInputInbox
    ) -> [(QuestionItem, [QuestionOption])]? {
        guard request.responseCapability == .writeBack else { return nil }
        // An asynchronous question shows only the next unanswered question and is submitted question by question; a synchronous question is answered and submitted as a whole group.
        let questions: [QuestionItem]
        if request.anchor.isBlocking {
            questions = request.prompt.questions
        } else {
            guard let question = firstUnansweredQuestion(in: request, inbox: inbox) else { return nil }
            questions = [question]
        }
        var result: [(QuestionItem, [QuestionOption])] = []
        result.reserveCapacity(questions.count)
        for question in questions {
            // If any question in the group cannot be answered on the Screen, the whole group goes through "Open on Mac": a synchronous group is submitted all at once, and partial answers have no exit.
            guard let options = answerOptions(for: question) else { return nil }
            result.append((question, options))
        }
        return result.isEmpty ? nil : result
    }

    static func firstUnansweredQuestion(
        in request: QuestionRequest,
        inbox: UserInputInbox
    ) -> QuestionItem? {
        let answers = inbox.questionAnswers[request.id] ?? [:]
        return request.prompt.questions.first { answers[$0.id] == nil }
    }

    static func hostInteraction(
        cardID: String,
        requestID: String,
        question: String,
        questionType: TaskCardQuestionType = .openOnMac,
        options: [(key: String, label: String)] = [("open-on-mac", "Open on Mac")]
    ) -> TaskCardInteractionSnapshot {
        let waitingID = TaskCardInteractionIdentifiers.waitingID(
            taskID: cardID,
            requestID: requestID,
            question: question
        )
        let projectedOptions = options.map { option in
            TaskCardInteractionOptionSnapshot(
                id: TaskCardInteractionIdentifiers.optionID(
                    waitingID: waitingID,
                    optionKey: option.key
                ),
                label: option.label,
                kind: .normal
            )
        }
        return TaskCardInteractionSnapshot(
            kind: .hostHandoff,
            waitingID: waitingID,
            question: question,
            options: projectedOptions,
            waiting: TaskCardWaitingPresentation(questionType: questionType, rightAction: .openOnMac)
        )
    }

    static func waitingInteraction(
        for request: QuestionRequest,
        cardID: String,
        current: ScreenAnswerableQuestion,
        draft: TaskCardWaitingDraft?
    ) -> TaskCardInteractionSnapshot {
        var projectedOptions = current.options.map { option in
            TaskCardInteractionOptionSnapshot(
                id: TaskCardInteractionIdentifiers.optionID(
                    waitingID: current.waitingID,
                    optionKey: option.id.optionKey
                ),
                label: option.label,
                kind: option.allowsFreeform ? .other : .normal
            )
        }
        // This kind of navigation item (back) is rendered only for the simulated screen; the wire encoding numbers by answer position and does not accept it.
        let includesBack = request.anchor.isBlocking && current.index > 0
        if includesBack {
            projectedOptions.append(TaskCardInteractionOptionSnapshot(
                id: TaskCardInteractionIdentifiers.navigationOptionID(
                    waitingID: current.waitingID,
                    action: screenBackOptionKey
                ),
                label: "Back",
                kind: .navigationBack
            ))
        }
        let questionType: TaskCardQuestionType =
            if case .multipleChoice = current.question.answerMode { .multipleChoice } else { .singleChoice }
        let rightAction: TaskCardRightAction
        if !request.anchor.isBlocking {
            rightAction = .submitQuestion
        } else if current.index == request.prompt.questions.count - 1 {
            rightAction = .submitGroup
        } else {
            rightAction = .nextQuestion
        }
        return TaskCardInteractionSnapshot(
            kind: .waiting,
            waitingID: current.waitingID,
            question: current.question.text,
            options: projectedOptions,
            waiting: TaskCardWaitingPresentation(
                questionType: questionType,
                rightAction: rightAction,
                allowsPreviousQuestion: includesBack,
                draft: draft
            )
        )
    }
}
