import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeApplication
import Testing

/// Codex IPC lane of `AgentWritebackCoordinator`: registration, writeback translation, error mapping, drain unfollow.
@Suite struct AgentWritebackCoordinatorIPCLaneTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "conv-1")
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private var inputID: UserInputID {
        UserInputID(
            turnID: TurnID(sessionID: sessionID, turnKey: "turn-1"),
            kind: .question,
            requestKey: "call_00_question"
        )
    }

    private var route: CodexIPCQuestionRoute {
        CodexIPCQuestionRoute(
            conversationID: "conv-1",
            requestID: .int(42),
            questions: [
                CodexIPCQuestionRoute.Question(
                    questionKey: "test_question",
                    optionLabelsByKey: ["SwiftPM": "SwiftPM (Recommended)", "Xcode": "Xcode Project"]
                )
            ]
        )
    }

    /// A submission isomorphic to the rollout parse product: optionKey == "SwiftPM" (the shape when the native id takes priority),
    /// the answer payload must be translated into a label.
    private func makeSubmission(capability: UserInputResponseCapability = .writeBack) throws -> QuestionSubmission {
        let request = try makeRequest(capability: capability)
        let question = try #require(request.prompt.questions.first)
        guard case .singleChoice(let options) = question.answerMode,
              let firstOption = options.first
        else {
            struct UnexpectedAnswerMode: Error {}
            throw UnexpectedAnswerMode()
        }
        let answer = try QuestionAnswer(
            question: question,
            value: .singleChoice(optionID: firstOption.id, freeformText: nil)
        )
        return try QuestionSubmission(request: request, answers: [answer])
    }

    private func makeRequest(capability: UserInputResponseCapability) throws -> QuestionRequest {
        let questionID = QuestionID(requestID: inputID, questionKey: "test_question")
        let options = [
            QuestionOption(
                id: QuestionOptionID(questionID: questionID, optionKey: "SwiftPM"),
                label: "SwiftPM (Recommended)"
            ),
            QuestionOption(
                id: QuestionOptionID(questionID: questionID, optionKey: "Xcode"),
                label: "Xcode Project"
            ),
        ]
        let item = QuestionItem(
            id: questionID,
            header: nil,
            text: "Which build system?",
            answerMode: .singleChoice(options: options)
        )
        return QuestionRequest(
            id: inputID,
            requestedAt: baseTime,
            anchor: .toolActivity(key: inputID.requestKey),
            responseCapability: capability,
            prompt: QuestionPrompt(questions: [item])
        )
    }

    // MARK: - Writeback translation

    @Test(arguments: ["optionKey", "freeText"])
    func submitTranslatesAnswerIntoReplyPayload(answerKind: String) async throws {
        let port = CodexIPCReplyPortSpy()
        let runtime = AgentWritebackCoordinator(transport: HookTransportSpy(), codexIpc: port)
        #expect(await runtime.registerIpcRoute(for: inputID, route: route))

        let expectedAnswer: String
        if answerKind == "optionKey" {
            // optionKey == "SwiftPM" (the shape when the native id wins): the answer payload must be turned into the label.
            try await runtime.submit(makeSubmission())
            expectedAnswer = "SwiftPM (Recommended)"
        } else {
            // A free-text answer is delivered as is.
            let questionID = QuestionID(requestID: inputID, questionKey: "test_question")
            let item = QuestionItem(
                id: questionID,
                header: nil,
                text: "Which build system?",
                answerMode: .freeText
            )
            let request = QuestionRequest(
                id: inputID,
                requestedAt: baseTime,
                anchor: .toolActivity(key: inputID.requestKey),
                responseCapability: .writeBack,
                prompt: QuestionPrompt(questions: [item])
            )
            let answer = try QuestionAnswer(question: item, value: .text("homebrew please"))
            let submission = try QuestionSubmission(request: request, answers: [answer])
            try await runtime.submit(submission)
            expectedAnswer = "homebrew please"
        }

        let submitted = await port.submitted
        #expect(submitted.count == 1)
        #expect(submitted[0].conversationID == "conv-1")
        #expect(submitted[0].requestID == .int(42))
        #expect(submitted[0].answers == ["test_question": [expectedAnswer]])
    }

    @Test func submitWithoutRouteThrowsRouteUnavailable() async throws {
        let runtime = AgentWritebackCoordinator(transport: HookTransportSpy(), codexIpc: CodexIPCReplyPortSpy())
        await #expect(throws: UserInputWritebackError.routeUnavailable) {
            try await runtime.submit(makeSubmission())
        }
    }

    @Test func connectionLostMapsToRouteUnavailableButSubmitFailedStaysRetryable() async throws {
        let port = CodexIPCReplyPortSpy()
        let runtime = AgentWritebackCoordinator(transport: HookTransportSpy(), codexIpc: port)
        await runtime.registerIpcRoute(for: inputID, route: route)

        await port.setError(.connectionLost)
        await #expect(throws: UserInputWritebackError.routeUnavailable) {
            try await runtime.submit(makeSubmission())
        }

        await port.setError(.submitFailed)
        await #expect(throws: UserInputWritebackError.transportFailed) {
            try await runtime.submit(makeSubmission())
        }
        // The route remains: transportFailed does not revoke the route (retryable).
        #expect(await runtime.hasIpcRoutes(conversationID: "conv-1"))
    }

    // MARK: - Registration conflicts

    @Test func ipcRouteConflictsWithHookLaneBidirectionally() async {
        let transport = HookTransportSpy()
        let runtime = AgentWritebackCoordinator(transport: transport, codexIpc: CodexIPCReplyPortSpy())
        let connectionID = HookTransportConnectionID()

        #expect(await runtime.registerBatch([inputID], on: connectionID))
        #expect(await runtime.registerIpcRoute(for: inputID, route: route) == false)

        let otherInput = UserInputID(
            turnID: inputID.turnID, kind: .question, requestKey: "call_other"
        )
        #expect(await runtime.registerIpcRoute(for: otherInput, route: route))
        #expect(await runtime.registerBatch([otherInput], on: connectionID) == false)
    }

    @Test func registerIpcRouteIsIdempotentForSameRoute() async {
        let runtime = AgentWritebackCoordinator(transport: HookTransportSpy(), codexIpc: CodexIPCReplyPortSpy())
        #expect(await runtime.registerIpcRoute(for: inputID, route: route))
        #expect(await runtime.registerIpcRoute(for: inputID, route: route))
    }

    // MARK: - Drain & reset

    @Test func drainKeepsFollowWhileRoutesRemainAndUnfollowsOnLastRoute() async {
        let port = CodexIPCReplyPortSpy()
        let runtime = AgentWritebackCoordinator(transport: HookTransportSpy(), codexIpc: port)
        let second = UserInputID(
            turnID: inputID.turnID, kind: .question, requestKey: "call_second"
        )
        await runtime.registerIpcRoute(for: inputID, route: route)
        await runtime.registerIpcRoute(for: second, route: route)
        #expect(await runtime.hasIpcRoutes(conversationID: "conv-1"))

        // Other routes remain: keep following, do not revoke the conversation subscription.
        await runtime.drain(requestIDs: [inputID])
        #expect(await port.unfollowed.isEmpty)
        #expect(await runtime.hasIpcRoutes(conversationID: "conv-1"))

        // The last route is gone: revoke follow and unsubscribe.
        await runtime.drain(requestIDs: [second])
        #expect(await port.unfollowed == ["conv-1"])
        #expect(await runtime.hasIpcRoutes(conversationID: "conv-1") == false)
    }

    @Test func removeIpcRoutesReturnsAllRegisteredInputs() async {
        let runtime = AgentWritebackCoordinator(transport: HookTransportSpy(), codexIpc: CodexIPCReplyPortSpy())
        await runtime.registerIpcRoute(for: inputID, route: route)
        let removed = await runtime.removeIpcRoutes()
        #expect(removed == [inputID])
        #expect(await runtime.hasIpcRoutes(conversationID: "conv-1") == false)
    }
}
