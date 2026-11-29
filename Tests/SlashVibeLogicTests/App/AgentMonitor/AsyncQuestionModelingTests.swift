import Foundation
import Testing
import SlashVibeDomain
import SlashVibeApplication

/// Domain modeling and reducer reduction regression tests for async questions (C06).
///
/// Core invariants:
/// - Anchor generalization: `QuestionAnchor` determines blocking order and partial-submission semantics;
/// - inbox: blocking anchors (sync questions) take priority over message anchors (async questions);
/// - submission: async questions allow a subset and reject an empty submission; sync questions still require the whole set;
/// - per-question accumulation: partial answers keep the card pending, and only full coverage closes the card;
/// - reducer: questionAnswers reduction, full-coverage drain, and a sync question rejects the update.
@Suite struct AsyncQuestionModelingTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "async-test-session")
    private let turnKey = "async-test-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    // MARK: - Construction helpers

    private var turnID: TurnID {
        TurnID(sessionID: sessionID, turnKey: turnKey)
    }

    private func asyncRequest(
        questions: [(text: String, options: [String])],
        capability: UserInputResponseCapability = .sourceOnly
    ) -> QuestionRequest {
        let inputID = UserInputID(turnID: turnID, kind: .question, requestKey: "call_async_1")
        let items = questions.enumerated().map { index, question in
            QuestionItem(
                id: QuestionID(
                    requestID: inputID,
                    questionKey: CodexAsyncQuestionParser.questionKey(
                        messageItemID: "call_async_1", index: index
                    )
                ),
                text: question.text,
                answerMode: .freeText
            )
        }
        return QuestionRequest(
            id: inputID,
            requestedAt: baseTime,
            anchor: .assistantMessage(key: "call_async_1"),
            responseCapability: capability,
            prompt: QuestionPrompt(questions: items)
        )
    }

    private func syncRequest() -> QuestionRequest {
        let inputID = UserInputID(turnID: turnID, kind: .question, requestKey: "call_sync_1")
        return QuestionRequest(
            id: inputID,
            requestedAt: baseTime,
            anchor: .toolActivity(key: "call_sync_1"),
            responseCapability: .writeBack,
            prompt: QuestionPrompt(questions: [
                QuestionItem(
                    id: QuestionID(requestID: inputID, questionKey: "Only"),
                    text: "Sync question text",
                    answerMode: .freeText
                )
            ])
        )
    }

    private func freeTextAnswer(
        _ question: QuestionItem, text: String
    ) -> QuestionAnswer {
        try! QuestionAnswer(question: question, value: .text(text))
    }

    // MARK: - Inbox blocking order

    @Test
    func inboxPrefersBlockingAnchorOverEarlierAsyncQuestion() {
        let asyncQuestion = asyncRequest(questions: [("Async question", [])])
        let syncQuestion = syncRequest()
        let inbox = UserInputInbox(requests: [
            .question(asyncQuestion),  // appears first
            .question(syncQuestion),   // appears later but blocks
        ])

        #expect(inbox.nextQuestion?.id == syncQuestion.id)
        #expect(inbox.pendingQuestions.map(\.id) == [syncQuestion.id, asyncQuestion.id])
    }

    // MARK: - Submission subset semantics

    @Test
    func asyncQuestionAcceptsPartialSubmission() throws {
        let request = asyncRequest(
            questions: [("First question", []), ("Second question", [])],
            capability: .writeBack
        )
        let submission = try QuestionSubmission(
            request: request,
            answers: [freeTextAnswer(request.prompt.questions[0], text: "Answer first only")]
        )
        #expect(submission.answers.count == 1)
        #expect(submission.answers[0].questionID == request.prompt.questions[0].id)
    }

    @Test
    func asyncQuestionRejectsEmptySubmission() {
        let request = asyncRequest(questions: [("Question", [])], capability: .writeBack)
        #expect(throws: QuestionSubmission.ValidationError.emptySubmission) {
            _ = try QuestionSubmission(request: request, answers: [])
        }
    }

    @Test
    func syncQuestionStillRequiresFullAnswerSet() {
        let request = syncRequest()
        do {
            _ = try QuestionSubmission(request: request, answers: [])
            Issue.record("expected missingAnswer")
        } catch let error as QuestionSubmission.ValidationError {
            guard case .missingAnswer = error else {
                Issue.record("expected missingAnswer, got \(error)")
                return
            }
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    // MARK: - Reducer reduction

    private func ingest(_ payload: AgentObservationPayload, into registry: AgentPresenceIndex)
        -> AgentObservationReduction {
        AgentObservationReducer.reduce(
            AgentObservation(
                sessionID: sessionID,
                occurredAt: baseTime,
                observedAt: baseTime,
                evidence: .directEvent,
                payload: payload
            ),
            in: registry
        )
    }

    private func admittedRegistry() -> AgentPresenceIndex {
        var registry = ingest(
            .turn(turnKey: turnKey, parentTurnKey: nil, observation: .started(TurnStartObservation())),
            into: AgentPresenceIndex()
        ).registry
        registry = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: sessionID,
                liveness: .alive(
                    AgentProcessIdentity(
                        pid: 8101, launchTime: baseTime.addingTimeInterval(-100), kind: .guiApp),
                    reliability: .authoritative),
                checkedAt: baseTime.addingTimeInterval(1)
            ),
            in: registry
        ).registry
        return registry
    }

    @Test
    func reducerAccumulatesAnswersAndDrainsOnlyOnFullCoverage() throws {
        var registry = admittedRegistry()

        let request = asyncRequest(questions: [("First question", []), ("Second question", [])])
        let inputID = request.id

        func questionUpdate(
            _ update: UserInputActivityUpdate
        ) -> AgentObservationPayload {
            .activity(
                turnKey: turnKey,
                observation: .userInput(
                    UserInputActivityObservation(
                        requestKey: inputID.requestKey, kind: .question, update: update
                    )
                )
            )
        }

        // build the card
        registry = ingest(
            questionUpdate(
                .requested(
                    .question(
                        QuestionRequestObservation(
                            anchor: request.anchor,
                            responseCapability: .sourceOnly,
                            prompt: QuestionPromptObservation(
                                questions: request.prompt.questions.map { item in
                                    QuestionItemObservation(
                                        questionKey: item.id.questionKey,
                                        text: item.text,
                                        answerMode: .freeText
                                    )
                                }
                            )
                        )
                    )
                )
            ),
            into: registry
        ).registry

        let presence = try #require(registry.presentPresences[sessionID])
        #expect(presence.inputInbox.nextQuestion?.id == inputID)

        // partial answers: stay pending, no drain
        let partialReduction = ingest(
            questionUpdate(
                .questionAnswers(QuestionAnswersObservation(answers: [
                    .init(questionKey: request.prompt.questions[0].id.questionKey, answer: "Answer one")
                ]))
            ),
            into: registry
        )
        registry = partialReduction.registry
        #expect(partialReduction.effects.isEmpty)
        #expect(try #require(registry.presentPresences[sessionID]).inputInbox.nextQuestion?.id == inputID)

        // fill in the rest: full coverage closes the card + drain
        let fullReduction = ingest(
            questionUpdate(
                .questionAnswers(QuestionAnswersObservation(answers: [
                    .init(questionKey: request.prompt.questions[1].id.questionKey, answer: "Answer two")
                ]))
            ),
            into: registry
        )
        registry = fullReduction.registry

        let presenceAfter = try #require(registry.presentPresences[sessionID])
        #expect(presenceAfter.inputInbox.nextQuestion == nil)
        var drained = Set<UserInputID>()
        for effect in fullReduction.effects {
            if case .drainResponseRoutes(let ids) = effect {
                drained.formUnion(ids)
            }
        }
        #expect(drained == [inputID])
    }

    @Test
    func reducerRejectsQuestionAnswersForSyncAnchoredRequest() throws {
        var registry = admittedRegistry()

        let request = syncRequest()
        registry = ingest(
            .activity(
                turnKey: turnKey,
                observation: .userInput(
                    UserInputActivityObservation(
                        requestKey: request.id.requestKey,
                        kind: .question,
                        update: .requested(
                            .question(
                                QuestionRequestObservation(
                                    anchor: request.anchor,
                                    responseCapability: .sourceOnly,
                                    prompt: QuestionPromptObservation(
                                        questions: [
                                            QuestionItemObservation(
                                                questionKey: "Only",
                                                text: "Sync question text",
                                                answerMode: .freeText
                                            )
                                        ]
                                    )
                                )
                            )
                        )
                    )
                )
            ),
            into: registry
        ).registry

        let reduction = ingest(
            .activity(
                turnKey: turnKey,
                observation: .userInput(
                    UserInputActivityObservation(
                        requestKey: request.id.requestKey,
                        kind: .question,
                        update: .questionAnswers(QuestionAnswersObservation(answers: [
                            .init(questionKey: "Only", answer: "Answer")
                        ]))
                    )
                )
            ),
            into: registry
        )

        guard case .rejected = reduction.disposition else {
            Issue.record("expected rejection for sync-anchored questionAnswers, got \(reduction)")
            return
        }
    }
}
