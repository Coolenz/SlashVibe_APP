import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApplication

@Suite
struct AgentMonitorDisplayProjectionTests {
    private let now = Date(timeIntervalSince1970: 1_785_000_000)

    @Test(arguments: [false, true])
    func asyncQuestionsProjectOnlyTheUnansweredChoice(firstAnswered: Bool) throws {
        let sessionID = SessionID(product: .codex, productSessionID: "async-choice")
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn")
        let requestID = UserInputID(turnID: turnID, kind: .question, requestKey: "async")
        let questions = ["First question", "Second question"].enumerated().map { index, text in
            let id = QuestionID(requestID: requestID, questionKey: "q\(index)")
            return QuestionItem(id: id, text: text, answerMode: .singleChoice(options: [
                QuestionOption(id: QuestionOptionID(questionID: id, optionKey: "yes"), label: "Yes"),
                QuestionOption(id: QuestionOptionID(questionID: id, optionKey: "no"), label: "No"),
            ]))
        }
        let request = QuestionRequest(
            id: requestID, requestedAt: now, anchor: .assistantMessage(key: requestID.requestKey),
            responseCapability: .writeBack, prompt: QuestionPrompt(questions: questions)
        )
        var activity = UserInputActivity(request: .question(request))
        if firstAnswered {
            activity.recordQuestionAnswers([questions[0].id: "Yes"], at: now)
        }
        let presence = AgentPresence(
            session: SessionDescriptor(id: sessionID, title: "Async"),
            turns: [turnID: Turn(
                id: turnID, startedAt: now,
                activityLog: TurnActivityLog(turnID: turnID, activities: [.userInput(activity)]),
                state: .working(lastActivityAt: now)
            )]
        )
        let snapshot = AgentMonitorSnapshot(presences: [sessionID: presence])
        let card = try #require(AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(from: snapshot).cards.first)
        let interaction = try #require(card.interaction)
        let expectedPrompt = questions[firstAnswered ? 1 : 0].text
        #expect(card.progressText == expectedPrompt)
        #expect(interaction.kind == .waiting)
        #expect(interaction.question == expectedPrompt)
        #expect(interaction.options.map(\.label) == ["Yes", "No"])
        // Async questions are submitted one by one, with no back position.
        #expect(interaction.waiting?.rightAction == .submitQuestion)
        #expect(interaction.waiting?.allowsPreviousQuestion == false)
    }

    @Test
    func historyIsIdleAndOnlyCompletionsAfterConnectionNeedAttention() {
        let history = presence(
            sessionKey: "history", title: "History", lastActivityAt: now,
            state: .completed(TurnCompletion(endedAt: now))
        )
        let working = presence(sessionKey: "working", title: "Working", lastActivityAt: now)
        let fresh = presence(
            sessionKey: "fresh", title: "Fresh", lastActivityAt: now,
            state: .completed(TurnCompletion(endedAt: now.addingTimeInterval(1)))
        )
        let board = AgentMonitorDisplayProjection(readyCompletionAfter: now, ordering: .needsYouFirst).makeTaskBoard(
            from: snapshot([history, working, fresh]),
            previousOrder: ["codex:history", "codex:working", "codex:fresh"],
            generatedAt: now.addingTimeInterval(100)
        )
        #expect(board.cards.map(\.title) == ["Fresh", "Working", "History"])
        #expect(board.cards.map(\.boardState) == [.check, .run, .idle])
        #expect(board.cards.last?.progressText == "Idle")
        #expect(history.status == .completed)
    }

    @Test
    func grokBotSessionUsesItsOwnProviderAndKeepsCodexCardsSeparate() {
        var codex = presence(sessionKey: "same-id", title: "Codex", lastActivityAt: now)
        codex.surface = .gui
        let grokID = SessionID(product: .grokBot, productSessionID: "same-id")
        let grokTurn = TurnID(sessionID: grokID, turnKey: "r1")
        let grok = AgentPresence(
            session: SessionDescriptor(id: grokID, title: "daily news"),
            turns: [grokTurn: Turn(
                id: grokTurn, startedAt: now.addingTimeInterval(-30), taskPrompt: "\u{67E5}\u{65B0}\u{95FB}", // "check the news" in Chinese
                activityLog: TurnActivityLog(turnID: grokTurn), state: .working(lastActivityAt: now)
            )]
        )
        let board = AgentMonitorDisplayProjection().makeTaskBoard(
            from: snapshot([codex, grok]), generatedAt: now
        )
        let byTitle = Dictionary(uniqueKeysWithValues: board.cards.map { ($0.title, $0) })
        #expect(board.cards.count == 2)
        #expect(byTitle["daily news"]?.providerCode == .grokBot)
        #expect(byTitle["Codex"]?.providerCode == .codexApp)
        #expect(board.cards.filter { $0.agentProduct == .grokBot }.map(\.title)
            == ["daily news"])
        #expect(Set(board.cards.map(\.id)).count == 2)
    }

    @Test
    func openCodeSessionStaysOffTheDeviceBoard() {
        // The dashboard shows Claude Code, Codex and Grok Bot. An OpenCode session with a running turn builds no card
        // (design/agents/opencode.md "Presentation").
        let codex = presence(sessionKey: "codex", title: "Codex", lastActivityAt: now)
        let openCodeID = SessionID(product: .openCode, productSessionID: "opencode")
        let turnID = TurnID(sessionID: openCodeID, turnKey: "turn-opencode")
        let openCode = AgentPresence(
            session: SessionDescriptor(id: openCodeID, title: "OpenCode"),
            turns: [turnID: Turn(
                id: turnID, startedAt: now.addingTimeInterval(-30), taskPrompt: "OpenCode",
                activityLog: TurnActivityLog(turnID: turnID), state: .working(lastActivityAt: now)
            )]
        )

        let board = AgentMonitorDisplayProjection().makeTaskBoard(
            from: snapshot([codex, openCode]), generatedAt: now)

        #expect(board.cards.map(\.title) == ["Codex"])
    }

    @Test
    func codexProviderCodesFollowTheObservedSessionSurfaceAndUnknownUsesTheCodexIcon() {
        var cli = presence(sessionKey: "cli", title: "Codex CLI", lastActivityAt: now)
        cli.surface = .cli
        let unknown = presence(sessionKey: "unknown", title: "Codex", lastActivityAt: now)
        let board = AgentMonitorDisplayProjection().makeTaskBoard(
            from: snapshot([cli, unknown]), generatedAt: now
        )
        let providers = Dictionary(uniqueKeysWithValues: board.cards.map { ($0.title, $0.providerCode) })
        #expect(providers["Codex CLI"] == .codexCLI)
        #expect(providers["Codex"] == .codexApp)
        #expect(board.cards.allSatisfy { $0.agentProduct == .codex })
    }

    @Test
    func workingElapsedTimeAdvancesWithoutNewActivity() throws {
        let task = presence(sessionKey: "working-time", title: "Working", lastActivityAt: now)
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        let initial = try #require(projector.makeTaskBoard(
            from: snapshot([task]), generatedAt: now
        ).cards.first)
        let later = try #require(projector.makeTaskBoard(
            from: snapshot([task]), generatedAt: now.addingTimeInterval(90)
        ).cards.first)

        #expect(initial.elapsedSeconds == 30)
        #expect(later.elapsedSeconds == 120)
    }

    @Test
    func terminalElapsedTimeUsesEventTimeAndStaysFrozenAcrossRefreshes() throws {
        // This turn started at now - 30 and ends at now + 30; even with delayed receipt or a rebuild it only worked for 60 seconds.
        let completion = TurnCompletion(endedAt: now.addingTimeInterval(30))
        let states: [TurnState] = [.completed(completion), .failed(completion), .aborted(completion)]
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        for state in states {
            let task = presence(
                sessionKey: "terminal-time", title: "Finished", lastActivityAt: now, state: state
            )
            for delay in [60.0, 1_350.0, 3_600.0] {
                let card = try #require(projector.makeTaskBoard(
                    from: snapshot([task]), generatedAt: now.addingTimeInterval(delay)
                ).cards.first)
                #expect(card.elapsedSeconds == 60)
            }
        }
    }

    @Test
    func nextTurnStartsItsOwnElapsedTimeInTheSameSession() throws {
        var task = presence(
            sessionKey: "next-turn-time", title: "Same session", lastActivityAt: now,
            state: .completed(TurnCompletion(endedAt: now.addingTimeInterval(30)))
        )
        let nextStart = now.addingTimeInterval(1_350)
        let nextID = TurnID(sessionID: task.id, turnKey: "next-turn")
        let previousID = try #require(task.currentMainTurn?.id)
        task.turns.removeValue(forKey: previousID)
        task.turns[nextID] = Turn(
            id: nextID, startedAt: nextStart, taskPrompt: "Next request",
            state: .working(lastActivityAt: nextStart)
        )

        let card = try #require(AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: snapshot([task]), generatedAt: nextStart.addingTimeInterval(10)
        ).cards.first)

        #expect(card.boardState == .run)
        #expect(card.elapsedSeconds == 10)
    }

    @Test
    func progressIsNotUsedAsReplyWhenNoCompletionExists() throws {
        var task = presence(sessionKey: "progress-only", title: "User prompt", lastActivityAt: now)
        let turnID = try #require(task.currentMainTurn?.id)
        task.turns[turnID]?.progress = TurnProgress(text: "Inspecting files", occurredAt: now)
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        var card = try #require(projector.makeTaskBoard(from: snapshot([task]), generatedAt: now).cards.first)
        #expect(card.progressText == "Inspecting files")
        #expect(card.promptText == "User prompt")
        #expect(card.replyText.isEmpty)

        task.turns[turnID]?.state = .completed(TurnCompletion(endedAt: now))
        card = try #require(projector.makeTaskBoard(from: snapshot([task]), generatedAt: now).cards.first)
        #expect(card.replyText.isEmpty)

        task.turns[turnID]?.state = .completed(TurnCompletion(text: "Actual reply", endedAt: now))
        card = try #require(projector.makeTaskBoard(from: snapshot([task]), generatedAt: now).cards.first)
        #expect(card.replyText == "Actual reply")
    }

    @Test
    func emptyObservationProducesEmptyBoard() {
        let board = AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(),
            generatedAt: now
        )

        #expect(board.cards.isEmpty)
        #expect(board.selectedCardID == nil)
        #expect(board.hiddenCount == 0)
    }

    @Test
    func twoTasksUseDeterministicOrderAndStableSelectionAcrossReorder() {
        let older = presence(
            sessionKey: "older",
            title: "Older task",
            lastActivityAt: now.addingTimeInterval(-10)
        )
        let newer = presence(
            sessionKey: "newer",
            title: "Newer task",
            lastActivityAt: now
        )
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        let initial = projector.makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [older.id: older, newer.id: newer]),
            generatedAt: now
        )
        let selected = initial.cards[1].id
        let repeated = projector.makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [newer.id: newer, older.id: older]),
            selectedCardID: selected,
            previousOrder: initial.cards.map(\.id),
            generatedAt: now
        )

        #expect(initial.cards.map(\.title) == ["Newer task", "Older task"])
        #expect(repeated.cards.map(\.title) == ["Newer task", "Older task"])
        #expect(repeated.selectedCardID == selected)
        #expect(repeated.cards.filter(\.isSelected).map(\.id) == [selected])
    }

    @Test
    func newerCompletionsPrecedeOlderOnesAcrossOldOrderAndNewTurns() {
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        // Both turns started 200 seconds ago; the completion time decides the order (effective activity is the later of start and completion).
        let early = presence(
            sessionKey: "early", title: "Early", lastActivityAt: now.addingTimeInterval(-200),
            state: .completed(TurnCompletion(text: "early result", endedAt: now))
        )
        var late = presence(
            sessionKey: "late", title: "Late", lastActivityAt: now.addingTimeInterval(-200),
            state: .completed(TurnCompletion(text: "late result", endedAt: now.addingTimeInterval(10)))
        )
        let initial = projector.makeTaskBoard(from: snapshot([late, early]), generatedAt: now)
        #expect(initial.cards.map(\.title) == ["Late", "Early"])
        let reversedOrder = Array(initial.cards.map(\.id).reversed())
        let selected = reversedOrder[0]
        let refreshed = projector.makeTaskBoard(
            from: snapshot([late, early]), selectedCardID: selected,
            previousOrder: reversedOrder, generatedAt: now.addingTimeInterval(1000)
        )
        #expect(refreshed.cards.map(\.title) == ["Late", "Early"])
        #expect(refreshed.selectedCardID == selected)

        // Late delivery of an older completion is ordered by endedAt, not arrival.
        late.turns[late.currentMainTurn!.id]?.state = .completed(
            TurnCompletion(text: "older completion", endedAt: now.addingTimeInterval(-10))
        )
        let delayed = projector.makeTaskBoard(
            from: snapshot([early, late]), previousOrder: refreshed.cards.map(\.id), generatedAt: now
        )
        #expect(delayed.cards.map(\.title) == ["Early", "Late"])

        // A subsequent completion in the same session moves to the top.
        late.turns[late.currentMainTurn!.id]?.state = .completed(
            TurnCompletion(text: "new result", endedAt: now.addingTimeInterval(20))
        )
        let nextTurn = projector.makeTaskBoard(
            from: snapshot([early, late]), previousOrder: delayed.cards.map(\.id), generatedAt: now
        )
        #expect(nextTurn.cards.map(\.title) == ["Late", "Early"])
    }

    @Test
    func sameTierOrdersByLatestActivity() {
        let first = presence(
            sessionKey: "first",
            title: "First",
            lastActivityAt: now.addingTimeInterval(-10)
        )
        let second = presence(
            sessionKey: "second",
            title: "Second",
            lastActivityAt: now.addingTimeInterval(-20)
        )
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        let initial = projector.makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [first.id: first, second.id: second]),
            generatedAt: now
        )
        var activeFirst = first
        let firstTurnID = activeFirst.currentMainTurn!.id
        activeFirst.turns[firstTurnID]?.state = .working(lastActivityAt: now.addingTimeInterval(100))
        let newcomer = presence(
            sessionKey: "new",
            title: "New",
            lastActivityAt: now.addingTimeInterval(50)
        )

        let updated = projector.makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [
                activeFirst.id: activeFirst,
                second.id: second,
                newcomer.id: newcomer,
            ]),
            previousOrder: initial.cards.map(\.id),
            generatedAt: now
        )

        // Within the same tier (in progress), order by effective activity time with the newer first; the previous position is no longer carried over.
        #expect(updated.cards.map(\.title) == ["New", "First", "Second"])
    }

    @Test
    func priorityChangeReordersAcrossPriorOrder() {
        let first = presence(
            sessionKey: "first",
            title: "First",
            lastActivityAt: now
        )
        var second = presence(
            sessionKey: "second",
            title: "Second",
            lastActivityAt: now.addingTimeInterval(-1)
        )
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        let initial = projector.makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [first.id: first, second.id: second]),
            generatedAt: now
        )
        let secondTurnID = second.currentMainTurn!.id
        second.turns[secondTurnID]?.state = .failed(
            TurnCompletion(text: "failed", endedAt: now.addingTimeInterval(1))
        )

        let updated = projector.makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [first.id: first, second.id: second]),
            previousOrder: initial.cards.map(\.id),
            generatedAt: now
        )

        #expect(initial.cards.map(\.title) == ["First", "Second"])
        #expect(updated.cards.map(\.title) == ["Second", "First"])
        #expect(updated.cards.map(\.boardState) == [.error, .run])
    }

    @Test(arguments: [false, true])
    func newNeedYouCardDisplacesAnOldLowPriorityCardFromVisibleCapacity(failureInsteadOfApproval: Bool) {
        let old = oldWorkingPresences()
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        let initial = projector.makeTaskBoard(
            from: snapshot(old),
            generatedAt: now
        )
        let newCard = failureInsteadOfApproval
            ? presence(
                sessionKey: "failure",
                title: "Failure",
                lastActivityAt: now.addingTimeInterval(1),
                state: .failed(TurnCompletion(text: "failed", endedAt: now.addingTimeInterval(1)))
            )
            : presence(
                sessionKey: "approval",
                title: "Approval",
                lastActivityAt: now.addingTimeInterval(1),
                requiresApproval: true
            )

        let updated = projector.makeTaskBoard(
            from: snapshot(old + [newCard]),
            previousOrder: initial.cards.map(\.id),
            generatedAt: now
        )

        let expectedState: BoardState = failureInsteadOfApproval ? .error : .approve
        #expect(updated.cards.count == AgentMonitorDisplayProjection.maximumTaskCount)
        #expect(updated.cards.first?.title == (failureInsteadOfApproval ? "Failure" : "Approval"))
        #expect(updated.cards.first?.boardState == expectedState)
        #expect(updated.hiddenCount == 1)
    }

    @Test
    func approvalDetailSurvivesWithoutJumpAnchorButOrdinaryHandoffDoesNot() throws {
        let approval = presence(
            sessionKey: "approval-detail",
            title: "Approval",
            lastActivityAt: now,
            requiresApproval: true
        )
        let ordinary = presence(
            sessionKey: "ordinary",
            title: "Ordinary",
            lastActivityAt: now.addingTimeInterval(-1)
        )

        let board = AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [
                approval.id: approval,
                ordinary.id: ordinary,
            ]),
            generatedAt: now
        )

        let approvalCard = try #require(board.cards.first { $0.title == "Approval" })
        let ordinaryCard = try #require(board.cards.first { $0.title == "Ordinary" })
        #expect(approvalCard.interaction?.kind == .hostHandoff)
        #expect(ordinaryCard.interaction == nil)
    }

    @Test
    func planApprovalExplainsThatThePlanIsCompleteAndContinuesOnMac() throws {
        let plan = presence(
            sessionKey: "plan-approval",
            title: "Plan approval",
            lastActivityAt: now,
            requiresPlanApproval: true
        )

        let card = try #require(AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [plan.id: plan]),
            generatedAt: now
        ).cards.first)

        #expect(card.boardState == .approve)
        #expect(card.progressText == "Plan complete · approve on Mac")
        #expect(card.interaction?.kind == .hostHandoff)
        #expect(card.interaction?.question == "Plan complete. Review and approve on Mac.")
    }

    @Test
    func writableSingleChoiceProjectsStableOptionsAndTheQuestionType() throws {
        let sessionID = SessionID(product: .codex, productSessionID: "choice")
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-choice")
        let requestID = UserInputID(turnID: turnID, kind: .question, requestKey: "request-choice")
        let questionID = QuestionID(requestID: requestID, questionKey: "framework")
        let swiftID = QuestionOptionID(questionID: questionID, optionKey: "swift")
        let rustID = QuestionOptionID(questionID: questionID, optionKey: "rust")
        let question = QuestionItem(
            id: questionID,
            text: "Choose a framework",
            answerMode: .singleChoice(options: [
                QuestionOption(id: swiftID, label: "Swift"),
                QuestionOption(id: rustID, label: "Rust"),
            ])
        )
        let request = QuestionRequest(
            id: requestID,
            requestedAt: now,
            anchor: .toolActivity(key: requestID.requestKey),
            responseCapability: .writeBack,
            prompt: QuestionPrompt(questions: [question])
        )
        let presence = AgentPresence(
            session: SessionDescriptor(id: sessionID, title: "Choice"),
            turns: [turnID: Turn(
                id: turnID,
                startedAt: now.addingTimeInterval(-10),
                taskPrompt: "Choice",
                activityLog: TurnActivityLog(
                    turnID: turnID,
                    activities: [.userInput(UserInputActivity(request: .question(request)))]
                ),
                state: .working(lastActivityAt: now)
            )]
        )
        let snapshot = AgentMonitorSnapshot(presences: [presence.id: presence])
        let card = try #require(AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: snapshot,
            generatedAt: now
        ).cards.first)
        let interaction = try #require(card.interaction)

        #expect(card.boardState == .input)
        #expect(interaction.kind == .waiting)
        #expect(interaction.options.map(\.label) == ["Swift", "Rust"])
        #expect(interaction.waiting?.questionType == .singleChoice)
        // Only one question: swiping right submits the whole group, with no back position and no draft.
        #expect(interaction.waiting?.rightAction == .submitGroup)
        #expect(interaction.waiting?.allowsPreviousQuestion == false)
        #expect(interaction.waiting?.draft == nil)
    }

    @Test
    func multiQuestionRequestProjectsOneQuestionAtATimeWithBackNavigation() throws {
        let sessionID = SessionID(product: .codex, productSessionID: "multi-choice")
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-multi-choice")
        let requestID = UserInputID(turnID: turnID, kind: .question, requestKey: "request-multi-choice")
        let firstID = QuestionID(requestID: requestID, questionKey: "language")
        let secondID = QuestionID(requestID: requestID, questionKey: "style")
        let request = QuestionRequest(
            id: requestID,
            requestedAt: now,
            anchor: .toolActivity(key: requestID.requestKey),
            responseCapability: .writeBack,
            prompt: QuestionPrompt(questions: [
                QuestionItem(
                    id: firstID,
                    text: "Choose a language",
                    answerMode: .singleChoice(options: [
                        QuestionOption(
                            id: QuestionOptionID(questionID: firstID, optionKey: "swift"),
                            label: "Swift"
                        ),
                        QuestionOption(
                            id: QuestionOptionID(questionID: firstID, optionKey: "rust"),
                            label: "Rust"
                        ),
                    ])
                ),
                QuestionItem(
                    id: secondID,
                    text: "Choose a style",
                    answerMode: .singleChoice(options: [
                        QuestionOption(
                            id: QuestionOptionID(questionID: secondID, optionKey: "simple"),
                            label: "Simple"
                        ),
                        QuestionOption(
                            id: QuestionOptionID(
                                questionID: secondID,
                                optionKey: "screen-question-back"
                            ),
                            label: "Detailed"
                        ),
                    ])
                ),
            ])
        )
        let presence = AgentPresence(
            session: SessionDescriptor(id: sessionID, title: "Multi choice"),
            turns: [turnID: Turn(
                id: turnID,
                startedAt: now,
                taskPrompt: "Multi choice",
                activityLog: TurnActivityLog(
                    turnID: turnID,
                    activities: [.userInput(UserInputActivity(request: .question(request)))]
                ),
                state: .working(lastActivityAt: now)
            )]
        )
        let snapshot = AgentMonitorSnapshot(presences: [presence.id: presence])
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        let firstCard = try #require(projector.makeTaskBoard(
            from: snapshot,
            generatedAt: now
        ).cards.first)
        let firstInteraction = try #require(firstCard.interaction)
        #expect(firstInteraction.question == "Choose a language")
        #expect(firstInteraction.options.map(\.label) == ["Swift", "Rust"])

        let secondCard = try #require(projector.makeTaskBoard(
            from: snapshot,
            questionProgressByCardID: [firstCard.id: ScreenQuestionProgress(
                request: request, cursor: 1, stagedAnswers: [:], draftShown: nil)],
            generatedAt: now
        ).cards.first)
        let secondInteraction = try #require(secondCard.interaction)
        #expect(secondInteraction.question == "Choose a style")
        #expect(secondInteraction.options.map(\.label) == ["Simple", "Detailed", "Back"])
        #expect(secondInteraction.waitingID != firstInteraction.waitingID)
        #expect(secondInteraction.waiting?.rightAction == .submitGroup)
        #expect(secondInteraction.waiting?.allowsPreviousQuestion == true)

        let back = try #require(secondInteraction.options.last)
        #expect(back.kind == .navigationBack)
        let providerOption = secondInteraction.options[1]
        #expect(providerOption.id != back.id)
        #expect(providerOption.kind == .normal)
    }

    @Test
    func groupsWithAnUnanswerableQuestionOpenOnMacAsAWhole() throws {
        let sessionID = SessionID(product: .codex, productSessionID: "mixed-group")
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-mixed")
        let requestID = UserInputID(turnID: turnID, kind: .question, requestKey: "mixed")
        let choiceID = QuestionID(requestID: requestID, questionKey: "choice")
        let detailID = QuestionID(requestID: requestID, questionKey: "details")
        let request = QuestionRequest(
            id: requestID,
            requestedAt: now,
            anchor: .toolActivity(key: requestID.requestKey),
            responseCapability: .writeBack,
            prompt: QuestionPrompt(questions: [
                QuestionItem(
                    id: choiceID,
                    text: "Pick one",
                    answerMode: .singleChoice(options: [
                        QuestionOption(id: QuestionOptionID(questionID: choiceID, optionKey: "a"), label: "A"),
                        QuestionOption(id: QuestionOptionID(questionID: choiceID, optionKey: "b"), label: "B"),
                    ])
                ),
                QuestionItem(id: detailID, text: "Tell me more", answerMode: .freeText),
            ])
        )
        let presence = AgentPresence(
            session: SessionDescriptor(id: sessionID, title: "Mixed"),
            turns: [turnID: Turn(
                id: turnID,
                startedAt: now,
                taskPrompt: "Mixed",
                activityLog: TurnActivityLog(
                    turnID: turnID,
                    activities: [.userInput(UserInputActivity(request: .question(request)))]
                ),
                state: .working(lastActivityAt: now)
            )]
        )
        let card = try #require(AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [presence.id: presence]),
            generatedAt: now
        ).cards.first)

        // A sync question is delivered all at once, so being able to answer the first question on Screen does not help: the whole group opens on the Mac.
        #expect(card.interaction?.kind == .hostHandoff)
        #expect(card.interaction?.question == "Pick one")
        #expect(card.interaction?.waiting?.questionType == .openOnMac)
    }

    @Test
    func questionsBeyondSixOptionsOpenOnMac() throws {
        let sessionID = SessionID(product: .codex, productSessionID: "many-options")
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-many")
        let requestID = UserInputID(turnID: turnID, kind: .question, requestKey: "many")
        let questionID = QuestionID(requestID: requestID, questionKey: "which")
        let request = QuestionRequest(
            id: requestID,
            requestedAt: now,
            anchor: .assistantMessage(key: requestID.requestKey),
            responseCapability: .writeBack,
            prompt: QuestionPrompt(questions: [
                QuestionItem(
                    id: questionID,
                    text: "Which one",
                    answerMode: .singleChoice(options: (0..<7).map { index in
                        QuestionOption(
                            id: QuestionOptionID(questionID: questionID, optionKey: "option-\(index)"),
                            label: "Option \(index)")
                    })
                ),
            ])
        )
        let presence = AgentPresence(
            session: SessionDescriptor(id: sessionID, title: "Many"),
            turns: [turnID: Turn(
                id: turnID,
                startedAt: now,
                taskPrompt: "Many",
                activityLog: TurnActivityLog(
                    turnID: turnID,
                    activities: [.userInput(UserInputActivity(request: .question(request)))]
                ),
                state: .working(lastActivityAt: now)
            )]
        )
        let card = try #require(AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [presence.id: presence]),
            generatedAt: now
        ).cards.first)

        #expect(card.interaction?.kind == .hostHandoff)
        #expect(card.interaction?.waiting?.questionType == .openOnMac)
    }

    @Test
    func unsupportedQuestionShapesRemainHostHandoffs() throws {
        let sessionID = SessionID(product: .codex, productSessionID: "free-text")
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-free-text")
        let requestID = UserInputID(turnID: turnID, kind: .question, requestKey: "request-free-text")
        let question = QuestionItem(
            id: QuestionID(requestID: requestID, questionKey: "details"),
            text: "Provide details",
            answerMode: .freeText
        )
        let request = QuestionRequest(
            id: requestID,
            requestedAt: now,
            anchor: .toolActivity(key: requestID.requestKey),
            responseCapability: .writeBack,
            prompt: QuestionPrompt(questions: [question])
        )
        let presence = AgentPresence(
            session: SessionDescriptor(id: sessionID, title: "Free text"),
            turns: [turnID: Turn(
                id: turnID,
                startedAt: now,
                taskPrompt: "Free text",
                activityLog: TurnActivityLog(
                    turnID: turnID,
                    activities: [.userInput(UserInputActivity(request: .question(request)))]
                ),
                state: .working(lastActivityAt: now)
            )]
        )

        let card = try #require(AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [presence.id: presence]),
            generatedAt: now
        ).cards.first)
        #expect(card.interaction?.kind == .hostHandoff)
        // A plain-text question uses question type 3 in field 8, and swiping right opens it on the Mac.
        #expect(card.interaction?.waiting?.questionType == .freeText)
    }

    @Test
    func selectionMovesToFirstVisibleCardWhenPriorityEvictsTheOldSelection() {
        let old = oldWorkingPresences()
        let projector = AgentMonitorDisplayProjection(ordering: .needsYouFirst)
        let initial = projector.makeTaskBoard(
            from: snapshot(old),
            generatedAt: now
        )
        let selected = initial.cards.last!.id
        let failure = presence(
            sessionKey: "failure",
            title: "Failure",
            lastActivityAt: now.addingTimeInterval(1),
            state: .failed(TurnCompletion(text: "failed", endedAt: now.addingTimeInterval(1)))
        )

        let updated = projector.makeTaskBoard(
            from: snapshot(old + [failure]),
            selectedCardID: selected,
            previousOrder: initial.cards.map(\.id),
            generatedAt: now
        )

        #expect(updated.cards.contains(where: { $0.id == selected }) == false)
        #expect(updated.selectedCardID == updated.cards.first?.id)
        #expect(updated.cards.first?.title == "Failure")
        #expect(updated.cards.filter(\.isSelected).map(\.id) == [updated.cards[0].id])
    }

    @Test
    func listIsOrderedBeforeItIsCutToTheTaskLimit() {
        let completed = (0..<20).map { index in
            presence(
                sessionKey: "completed-\(index)", title: "Completed \(index)",
                lastActivityAt: now.addingTimeInterval(-1000),
                state: .completed(TurnCompletion(endedAt: now.addingTimeInterval(-Double(index))))
            )
        }
        let staleError = presence(
            sessionKey: "stale-error", title: "Stale error", lastActivityAt: now.addingTimeInterval(-2000),
            state: .failed(TurnCompletion(endedAt: now.addingTimeInterval(-1500)))
        )
        let board = AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(from: snapshot(completed + [staleError]), generatedAt: now)
        // Sort first, then truncate: an errored session is at the front no matter how old, and what gets truncated is the completed items at the end.
        #expect(board.cards.map(\.title) == ["Stale error"] + (0..<19).map { "Completed \($0)" })
        #expect(board.hiddenCount == 1)
        #expect(board.selectedCardID == board.cards.first?.id)
    }

    @Test
    func thirtyTwoTasksAreCappedToScreenCapacityAndCountHiddenCards() {
        let presences = (0..<32).map { index in
            presence(
                sessionKey: "task-\(index)",
                title: "Task \(index)",
                lastActivityAt: now.addingTimeInterval(-Double(index))
            )
        }
        let board = AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(presences: Dictionary(uniqueKeysWithValues: presences.map { ($0.id, $0) })),
            generatedAt: now
        )

        #expect(board.cards.count == 20)
        #expect(board.hiddenCount == 12)
        #expect(board.cards[6].title == "Task 6")
        #expect(board.cards.last?.title == "Task 19")
        #expect(board.cards.filter(\.isSelected).count == 1)
    }

    @Test
    func observationsWithoutCurrentTurnDoNotBecomeScreenTasks() {
        let sessionID = SessionID(product: .codex, productSessionID: "history")
        let history = AgentPresence(
            session: SessionDescriptor(id: sessionID, title: "Historical task")
        )
        let active = presence(sessionKey: "active", title: "Active task", lastActivityAt: now)

        let board = AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [history.id: history, active.id: active]),
            generatedAt: now
        )

        #expect(board.cards.map(\.title) == ["Active task"])
        #expect(board.hiddenCount == 0)
    }

    @Test
    func terminalAndNotStartedTurnsKeepExplicitIdleAndCheckSemantics() {
        let completed = presence(
            sessionKey: "completed",
            title: "Completed",
            lastActivityAt: now,
            state: .completed(TurnCompletion(text: "done", endedAt: now))
        )
        let aborted = presence(
            sessionKey: "aborted",
            title: "Aborted",
            lastActivityAt: now.addingTimeInterval(-1),
            state: .aborted(TurnCompletion(text: "stopped", endedAt: now.addingTimeInterval(-1)))
        )
        let ready = AgentPresence(
            session: SessionDescriptor(
                id: SessionID(product: .codex, productSessionID: "ready"),
                title: "Ready"
            )
        )

        let board = AgentMonitorDisplayProjection(ordering: .needsYouFirst).makeTaskBoard(
            from: AgentMonitorSnapshot(presences: [
                completed.id: completed,
                aborted.id: aborted,
                ready.id: ready,
            ]),
            generatedAt: now
        )

        #expect(board.cards.map(\.boardState) == [.check, .idle])
        #expect(board.cards.map(\.title) == ["Completed", "Aborted"])
        // A presence without a current turn is intentionally not a task card;
        // UNKNOWN has no authoritative Agent Monitor source yet.
    }

    @Test
    func newestResponseOrderFollowsTheLatestAgentReply() {
        let projector = AgentMonitorDisplayProjection(ordering: .newestResponse)
        let working = presence(sessionKey: "working", title: "Working", lastActivityAt: now.addingTimeInterval(100))
        let finished = presence(
            sessionKey: "finished", title: "Finished", lastActivityAt: now,
            state: .completed(TurnCompletion(text: "done", endedAt: now.addingTimeInterval(60)))
        )
        let waiting = presence(sessionKey: "waiting", title: "Waiting", lastActivityAt: now.addingTimeInterval(30),
                               requiresApproval: true)
        let board = projector.makeTaskBoard(from: snapshot([working, finished, waiting]), generatedAt: now)
        // working counts from the start of this turn (100 − 30 = 70), later than finished's 60 and earlier than the one with no updates.
        #expect(board.cards.map(\.title) == ["Working", "Finished", "Waiting"])
    }

    private func presence(
        sessionKey: String,
        title: String,
        lastActivityAt: Date,
        state: TurnState? = nil,
        requiresApproval: Bool = false,
        requiresPlanApproval: Bool = false
    ) -> AgentPresence {
        let sessionID = SessionID(product: .codex, productSessionID: sessionKey)
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-\(sessionKey)")
        let activityLog: TurnActivityLog
        if requiresPlanApproval {
            let requestKey = "plan-approval-\(sessionKey)"
            let request = PlanApprovalRequest(
                id: UserInputID(turnID: turnID, kind: .planApproval, requestKey: requestKey),
                requestedAt: lastActivityAt,
                anchor: .assistantMessage(key: requestKey),
                responseCapability: .sourceOnly,
                prompt: PlanApprovalPrompt(plan: "Implement the approved plan."),
                responseOptions: []
            )
            activityLog = TurnActivityLog(
                turnID: turnID,
                activities: [.userInput(UserInputActivity(request: .planApproval(request)))]
            )
        } else if requiresApproval {
            let requestKey = "approval-\(sessionKey)"
            let request = ApprovalRequest(
                id: UserInputID(turnID: turnID, kind: .approval, requestKey: requestKey),
                requestedAt: lastActivityAt,
                toolActivityKey: requestKey,
                responseCapability: .sourceOnly,
                prompt: ApprovalPrompt(operation: .shell(command: "true"))
            )
            activityLog = TurnActivityLog(
                turnID: turnID,
                activities: [.userInput(UserInputActivity(request: .approval(request)))]
            )
        } else {
            activityLog = TurnActivityLog(turnID: turnID)
        }
        return AgentPresence(
            session: SessionDescriptor(id: sessionID, title: title),
            turns: [turnID: Turn(
                id: turnID,
                startedAt: lastActivityAt.addingTimeInterval(-30),
                taskPrompt: title,
                activityLog: activityLog,
                state: state ?? .working(lastActivityAt: lastActivityAt)
            )]
        )
    }

    private func oldWorkingPresences() -> [AgentPresence] {
        (0..<AgentMonitorDisplayProjection.maximumTaskCount).map { index in
            presence(
                sessionKey: "old-\(index)",
                title: "Old \(index)",
                lastActivityAt: now.addingTimeInterval(-Double(index))
            )
        }
    }

    private func snapshot(_ presences: [AgentPresence]) -> AgentMonitorSnapshot {
        AgentMonitorSnapshot(
            presences: Dictionary(uniqueKeysWithValues: presences.map { ($0.id, $0) })
        )
    }
}
