import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeApplication
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceProtocols

@MainActor
@Suite
struct ScreenQuestionWorkflowTests {
    private func snapshot(
        blocking: Bool = false,
        answered: [Int] = [],
        multipleChoice: Bool = false
    ) -> AgentMonitorSnapshot {
        let now = Date(timeIntervalSince1970: 1_785_000_000)
        let session = SessionID(product: .codex, productSessionID: "waiting-regression")
        let turn = TurnID(sessionID: session, turnKey: "turn")
        let requestID = UserInputID(turnID: turn, kind: .question, requestKey: "request")
        let questions = (0..<2).map { index in
            let id = QuestionID(requestID: requestID, questionKey: "q\(index)")
            let options = [
                QuestionOption(id: QuestionOptionID(questionID: id, optionKey: "yes"), label: "Yes"),
                QuestionOption(id: QuestionOptionID(questionID: id, optionKey: "no"), label: "No"),
                QuestionOption(id: QuestionOptionID(questionID: id, optionKey: "custom"),
                               label: "Other", allowsFreeform: true),
            ]
            return QuestionItem(
                id: id, text: "Question \(index)",
                answerMode: multipleChoice ? .multipleChoice(options: options) : .singleChoice(options: options))
        }
        let request = QuestionRequest(
            id: requestID, requestedAt: now,
            anchor: blocking ? .toolActivity(key: requestID.requestKey) : .assistantMessage(key: requestID.requestKey),
            responseCapability: .writeBack, prompt: QuestionPrompt(questions: questions)
        )
        var activity = UserInputActivity(request: .question(request))
        for index in answered { activity.recordQuestionAnswers([questions[index].id: "Already answered on Mac"], at: now) }
        let presence = AgentPresence(
            session: SessionDescriptor(id: session, title: "Waiting regression"),
            turns: [turn: Turn(id: turn, startedAt: now,
                                   activityLog: TurnActivityLog(turnID: turn, activities: [.userInput(activity)]),
                                   state: .working(lastActivityAt: now))]
        )
        return AgentMonitorSnapshot(presences: [session: presence])
    }

    private func card(
        _ snapshot: AgentMonitorSnapshot,
        workflow: ScreenQuestionWorkflow
    ) throws -> TaskCardSnapshot {
        try #require(AgentMonitorDisplayProjection().makeTaskBoard(
            from: snapshot,
            questionProgressByCardID: workflow.questionProgressByCardID
        ).cards.first)
    }

    private func select(
        _ option: TaskCardInteractionOptionSnapshot,
        on card: TaskCardSnapshot,
        workflow: ScreenQuestionWorkflow,
        snapshot: AgentMonitorSnapshot
    ) throws -> ScreenQuestionWorkflow.Result {
        let interaction = try #require(card.interaction)
        let taskID = TaskCardInteractionIdentifiers.taskID(for: card.id)
        if option.kind == .navigationBack {
            return workflow.handlePreviousQuestion(
                taskID: taskID, waitingID: interaction.waitingID,
                renderedInteraction: interaction, snapshot: snapshot, previousOrder: [])
        }
        return workflow.handleWaitingSelection(
            taskID: taskID, waitingID: interaction.waitingID,
            selection: [option.id], dictationRound: nil,
            renderedInteraction: interaction, snapshot: snapshot, previousOrder: [])
    }

    @Test
    func blockingGroupStagesAnswersRestoresDraftAndSubmitsOnce() throws {
        let workflow = ScreenQuestionWorkflow()
        let source = snapshot(blocking: true)
        var current = try card(source, workflow: workflow)
        let firstInteraction = try #require(current.interaction)
        #expect(firstInteraction.waiting?.rightAction == .nextQuestion)
        #expect(firstInteraction.waiting?.allowsPreviousQuestion == false)
        #expect(firstInteraction.waiting?.draft == nil)

        guard case .mutated(let staged) = try select(firstInteraction.options[0], on: current,
                                                     workflow: workflow, snapshot: source),
              staged.submission == nil else {
            Issue.record("Expected a staged answer without submission"); return
        }
        current = try card(source, workflow: workflow)
        #expect(current.interaction?.question == "Question 1")
        #expect(current.interaction?.waiting?.rightAction == .submitGroup)
        #expect(current.interaction?.waiting?.allowsPreviousQuestion == true)
        #expect(current.interaction?.waiting?.draft == nil)

        // Back to the previous question: the answer is kept as a draft and sent down with field 8.
        let back = try #require(current.interaction?.options.last)
        #expect(back.kind == .navigationBack)
        guard case .mutated = try select(back, on: current, workflow: workflow, snapshot: source) else {
            Issue.record("Expected a return to the previous question"); return
        }
        current = try card(source, workflow: workflow)
        #expect(current.interaction?.question == "Question 0")
        let draft = try #require(current.interaction?.waiting?.draft)
        #expect(draft.selectedOptionIDs == [firstInteraction.options[0].id])
        #expect(draft.other == nil)

        // Advance as-is; the draft is not lost.
        guard case .mutated(let advanced) = try select(
            try #require(current.interaction?.options[0]),
            on: current, workflow: workflow, snapshot: source),
              advanced.submission == nil else {
            Issue.record("Expected the staged answer to advance again"); return
        }
        current = try card(source, workflow: workflow)
        guard case .mutated(let submitted) = try select(
            try #require(current.interaction?.options[1]),
            on: current, workflow: workflow, snapshot: source) else {
            Issue.record("Expected the whole group to submit"); return
        }
        let submission = try #require(submitted.submission)
        #expect(submission.value.answers.map(\.questionID.questionKey) == ["q0", "q1"])

        // Retry after an upstream failure: the whole group of drafts and the cursor are kept.
        #expect(workflow.releaseSubmission(cardID: submission.cardID, request: submission.request))
        guard case .mutated(let retried) = try select(
            try #require(current.interaction?.options[1]),
            on: current, workflow: workflow, snapshot: source) else {
            Issue.record("Expected the retry to submit again"); return
        }
        #expect(retried.submission?.value.answers.map(\.questionID.questionKey) == ["q0", "q1"])
    }

    @Test
    func multipleChoiceSubmitsEverySelectedOptionInOneAnswer() throws {
        let workflow = ScreenQuestionWorkflow()
        let source = snapshot(multipleChoice: true)
        let current = try card(source, workflow: workflow)
        let interaction = try #require(current.interaction)
        #expect(interaction.waiting?.questionType == .multipleChoice)
        #expect(interaction.waiting?.rightAction == .submitQuestion)

        guard case .mutated(let mutation) = workflow.handleWaitingSelection(
            taskID: TaskCardInteractionIdentifiers.taskID(for: current.id),
            waitingID: interaction.waitingID,
            selection: [interaction.options[0].id, interaction.options[1].id],
            dictationRound: nil,
            renderedInteraction: interaction,
            snapshot: source,
            previousOrder: []) else {
            Issue.record("Expected a multiple-choice submission"); return
        }
        let submission = try #require(mutation.submission)
        #expect(submission.value.answers.count == 1)
        #expect(submission.value.answers[0].value == .multipleChoice(
            optionIDs: [
                QuestionOptionID(
                    questionID: QuestionID(
                        requestID: submission.value.requestID,
                        questionKey: "q0"),
                    optionKey: "yes"),
                QuestionOptionID(
                    questionID: QuestionID(
                        requestID: submission.value.requestID,
                        questionKey: "q0"),
                    optionKey: "no"),
            ],
            freeformText: nil))
        // Block duplicate submissions until the snapshot observes the answer.
        guard case .rejected = workflow.handleWaitingSelection(
            taskID: TaskCardInteractionIdentifiers.taskID(for: current.id),
            waitingID: interaction.waitingID,
            selection: [interaction.options[0].id],
            dictationRound: nil,
            renderedInteraction: interaction,
            snapshot: source,
            previousOrder: []) else {
            Issue.record("A submission awaiting observation must reject duplicates"); return
        }
    }

    @Test
    func otherWithoutAStagedDictationRoundIsRejected() throws {
        let workflow = ScreenQuestionWorkflow()
        let source = snapshot()
        let current = try card(source, workflow: workflow)
        let interaction = try #require(current.interaction)
        let other = try #require(interaction.options.first { $0.kind == .other })

        guard case .rejected = workflow.handleWaitingSelection(
            taskID: TaskCardInteractionIdentifiers.taskID(for: current.id),
            waitingID: interaction.waitingID,
            selection: [other.id],
            dictationRound: nil,
            renderedInteraction: interaction,
            snapshot: source,
            previousOrder: []) else {
            Issue.record("Other without a dictation round must be rejected"); return
        }
        // There is a round but the host has no matching dictation result: reply "round unavailable", and the device stays on this question to dictate again.
        guard case .staleDictationRound = workflow.handleWaitingSelection(
            taskID: TaskCardInteractionIdentifiers.taskID(for: current.id),
            waitingID: interaction.waitingID,
            selection: [other.id],
            dictationRound: 19,
            renderedInteraction: interaction,
            snapshot: source,
            previousOrder: []) else {
            Issue.record("An unknown dictation round must be reported as stale"); return
        }
    }
}
