import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeApplication
import Testing

/// `CodexIPCRouteIngress` end to end: rollout-side sourceOnly question → IPC snapshot hit →
/// route registration + capability upgrade → island submission → translated write-back → resolve + drain unfollow;
/// plus the two failure paths of mismatch / connection reset (silent + log event).
@Suite struct CodexIPCRouteIngressTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "conv-1")
    /// The base point is anchored to the real clock: this suite drives the real `CodexIPCRouteIngress`, whose replayed
    /// observation carries `observedAt: Date()` — the synthetic base must be on the same axis, otherwise
    /// the judging clock is pulled months away from the synthetic time and fresh items hide the session.
    private let baseTime = Date()

    private var inputID: UserInputID {
        UserInputID(
            turnID: TurnID(sessionID: sessionID, turnKey: "turn-1"),
            kind: .question,
            requestKey: "call_00_question"
        )
    }

    // MARK: - Happy path

    @Test func upgradesCapabilitySubmitsAndDrainsEndToEnd() async throws {
        let harness = await makeHarness()
        let coordinator = harness.coordinator
        let port = harness.port

        await port.setPending([
            CodexIPCPendingQuestionRequest(
                conversationID: "conv-1",
                requestID: .int(12),
                questions: [
                    CodexIPCPendingQuestionRequest.Question(
                        id: "test_question",
                        text: "Which build system?",
                        optionLabels: ["SwiftPM (Recommended)", "Xcode project"]
                    )
                ]
            )
        ])

        await coordinator.ingest(rolloutBatch())
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: sessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
            checkedAt: baseTime.addingTimeInterval(30)
        )])

        // capability upgrade (ingress consumes the snapshot → parses → registers → replays the writeBack observation).
        let upgradedSnapshot = try await pollSnapshot(of: coordinator) { snapshot in
            self.pendingQuestion(in: snapshot)?.responseCapability == .writeBack
        }
        #expect(await harness.runtime.hasIpcRoutes(conversationID: "conv-1"))
        #expect(await port.pendingCalls == ["conv-1"])
        #expect(await port.unfollowed.isEmpty)

        // island submission: build the submission from the upgraded request (same source as the UI).
        let request = try #require(pendingQuestion(in: upgradedSnapshot))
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
        try await coordinator.submit(QuestionSubmission(request: request, answers: [answer]))

        let submitted = await port.submitted
        #expect(submitted.count == 1)
        #expect(submitted[0].conversationID == "conv-1")
        #expect(submitted[0].requestID == .int(12))
        #expect(submitted[0].answers == ["test_question": ["SwiftPM (Recommended)"]])

        // Submission succeeds → resolve + drain → unfollow.
        // Note: after resolve the activity is no longer pending, so observe it by "has a resolution" rather than
        // isPending.
        let resolved = try await pollSnapshot(of: coordinator) { snapshot in
            self.resolvedUserInput(in: snapshot) != nil
        }
        #expect(resolved.presences[sessionID] != nil)
        #expect(await port.unfollowed == ["conv-1"])
        #expect(await harness.runtime.hasIpcRoutes(conversationID: "conv-1") == false)
    }

    // MARK: - Channel absent: retry after the desktop comes back

    /// A missing socket is not a one-shot failure: the desktop may still be starting. Once the channel
    /// is back, the next snapshot must retry and upgrade the question to writeBack.
    @Test func socketUnavailableIsRetriedWhenTheDesktopComesBack() async throws {
        let harness = await makeHarness(retryDelay: 0)
        let coordinator = harness.coordinator
        let port = harness.port

        await port.setPending([
            CodexIPCPendingQuestionRequest(
                conversationID: "conv-1",
                requestID: .int(12),
                questions: [
                    CodexIPCPendingQuestionRequest.Question(
                        id: "test_question",
                        text: "Which build system?",
                        optionLabels: ["SwiftPM (Recommended)", "Xcode project"]
                    )
                ]
            )
        ])
        await port.setError(.socketUnavailable)

        await coordinator.ingest(rolloutBatch())
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .alive(
                AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp),
                reliability: .authoritative
            ),
            checkedAt: baseTime.addingTimeInterval(30)
        )])

        try await waitUntil { await port.pendingCalls == ["conv-1"] }
        #expect(await harness.runtime.hasIpcRoutes(conversationID: "conv-1") == false)

        await port.setError(nil)
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .alive(
                AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp),
                reliability: .authoritative
            ),
            checkedAt: baseTime.addingTimeInterval(33)
        )])

        _ = try await pollSnapshot(of: coordinator) { snapshot in
            self.pendingQuestion(in: snapshot)?.responseCapability == .writeBack
        }
        #expect(await port.pendingCalls.count == 2)
        #expect(await harness.runtime.hasIpcRoutes(conversationID: "conv-1"))
    }

    // MARK: - Mismatch stays sourceOnly, single attempt

    @Test func snapshotWithoutMatchingQuestionStaysSourceOnlyAndUnfollows() async throws {
        let harness = await makeHarness()
        let coordinator = harness.coordinator
        let port = harness.port

        // The snapshot holds a different question (questionKey mismatch).
        await port.setPending([
            CodexIPCPendingQuestionRequest(
                conversationID: "conv-1",
                requestID: .int(99),
                questions: [
                    CodexIPCPendingQuestionRequest.Question(
                        id: "different_question", text: "Else?", optionLabels: []
                    )
                ]
            )
        ])

        await coordinator.ingest(rolloutBatch())
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: sessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
            checkedAt: baseTime.addingTimeInterval(30)
        )])

        // Wait for ingress to finish one parse (unfollow arriving = the resolve flow has completed).
        try await waitUntil { await port.unfollowed == ["conv-1"] }

        let snapshot = try #require(await latestSnapshot(of: coordinator))
        #expect(pendingQuestion(in: snapshot)?.responseCapability == .sourceOnly)
        #expect(await harness.runtime.hasIpcRoutes(conversationID: "conv-1") == false)
        #expect(await port.pendingCalls == ["conv-1"])

        // Single attempt: after idling for a while, check again — the parse count does not grow.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await port.pendingCalls.count == 1)
    }

    // MARK: - Connection reset downgrades

    @Test func connectionResetRemovesRoutesAndDowngradesCapability() async throws {
        let harness = await makeHarness()
        let coordinator = harness.coordinator
        let port = harness.port

        await port.setPending([
            CodexIPCPendingQuestionRequest(
                conversationID: "conv-1",
                requestID: .int(12),
                questions: [
                    CodexIPCPendingQuestionRequest.Question(
                        id: "test_question", text: "Which build system?",
                        optionLabels: ["SwiftPM (Recommended)", "Xcode project"]
                    )
                ]
            )
        ])
        await coordinator.ingest(rolloutBatch())
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: sessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
            checkedAt: baseTime.addingTimeInterval(30)
        )])
        _ = try await pollSnapshot(of: coordinator) { snapshot in
            self.pendingQuestion(in: snapshot)?.responseCapability == .writeBack
        }

        // Clear pending before the reset: by design "re-parsing is allowed after a reset"; if the snapshot still holds that question,
        // ingress would immediately re-follow it and upgrade back to writeBack (sourceOnly is only transient).
        // After clearing, the degraded state is stable to assert, and `pendingCalls >= 2` still verifies that a re-parse was attempted.
        await port.setPending([])
        await port.simulateReset()

        let downgraded = try await pollSnapshot(of: coordinator) { snapshot in
            self.pendingQuestion(in: snapshot)?.responseCapability == .sourceOnly
        }
        #expect(downgraded.presences[sessionID] != nil)
        #expect(await harness.runtime.hasIpcRoutes(conversationID: "conv-1") == false)

        // Re-parsing is allowed after a reset: the next snapshot round tries again (attempted has been cleared).
        // Re-parsing finds no pending → release the follow.
        _ = try await waitUntil { await port.pendingCalls.count >= 2 }
        #expect(await port.unfollowed == ["conv-1"])
    }

    @Test func suspendAndResumeReprocessesLatestSnapshotAfterReset() async throws {
        let harness = await makeHarness()
        let coordinator = harness.coordinator
        let port = harness.port
        let laneEvents = LaneEventLog()
        await laneEvents.collect(harness.ingress.events)

        let pending = CodexIPCPendingQuestionRequest(
            conversationID: "conv-1",
            requestID: .int(12),
            questions: [
                CodexIPCPendingQuestionRequest.Question(
                    id: "test_question", text: "Which build system?", optionLabels: ["SwiftPM"]
                )
            ]
        )
        await port.setPending([pending])
        await coordinator.ingest(rolloutBatch())
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: sessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
            checkedAt: baseTime.addingTimeInterval(30)
        )])
        _ = try await pollSnapshot(of: coordinator) { snapshot in
            self.pendingQuestion(in: snapshot)?.responseCapability == .writeBack
        }

        // Gate deactivation revokes the old route; it also verifies that the capability in the snapshot is explicitly downgraded to sourceOnly.
        await harness.ingress.deactivate()
        let removed = await harness.runtime.deactivate()
        #expect(removed == [inputID])
        await coordinator.ingest(ResponseRouteUnavailable(
            sessionID: sessionID, inputID: inputID,
            detectedAt: baseTime.addingTimeInterval(60)
        ))
        _ = try await pollSnapshot(of: coordinator) { snapshot in
            self.pendingQuestion(in: snapshot)?.responseCapability == .sourceOnly
        }

        // A reset can arrive while the lane is suspended. It must not end the reset consumer, and resume must actively scan the latest snapshot.
        await port.simulateReset()
        // The reset's consumer takes the event in a turn of its own. Wait for its record while the lane is still suspended: examined only
        // after the reactivation, the reset revokes the route the resume scan has just registered.
        try await waitUntil { await laneEvents.contains(.connectionResetIgnored) }
        await harness.ingress.activate()
        _ = try await pollSnapshot(of: coordinator) { snapshot in
            self.pendingQuestion(in: snapshot)?.responseCapability == .writeBack
        }
        #expect(await port.pendingCalls.count >= 2)
        #expect(await harness.runtime.hasIpcRoutes(conversationID: "conv-1"))

        // The reset consumer survived the suspended reset: a reset after resume is handled, and it revokes the route the resume scan registered.
        await port.simulateReset()
        try await waitUntil { await laneEvents.contains(.connectionReset(removedRouteCount: 1)) }
    }

    // MARK: - Lifecycle

    @Test func stopFinishesDiagnosticsStream() async throws {
        let harness = await makeHarness()
        final class EndedBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            var ended: Bool {
                lock.lock(); defer { lock.unlock() }
                return value
            }
            func mark() {
                lock.lock(); defer { lock.unlock() }
                value = true
            }
        }
        let box = EndedBox()
        let consumer = Task {
            let events = await harness.ingress.events
            for await _ in events {}
            box.mark()
        }
        await harness.ingress.shutdown()
        // After shutdown() ends the event stream, the consumer Task must wind down naturally (otherwise it stays suspended holding ingress).
        try await waitUntil(timeout: 2) { box.ended }
        consumer.cancel()
    }

    // MARK: - Harness & fixtures

    private struct Harness {
        let coordinator: AgentMonitorCoordinator
        let runtime: AgentWritebackCoordinator
        let port: CodexIPCReplyPortSpy
        let ingress: CodexIPCRouteIngress
    }

    private func makeHarness(retryDelay: TimeInterval = 10) async -> Harness {
        let port = CodexIPCReplyPortSpy()
        let runtime = AgentWritebackCoordinator(transport: HookTransportSpy(), codexIpc: port)
        let coordinator = AgentMonitorCoordinator(
            drainPort: runtime,
            completionPort: CompletionJumpPortSpy(),
            writebackPort: runtime,
            jumpPort: CompletionJumpPortSpy()
        )
        let ingress = CodexIPCRouteIngress(
            port: port, routeRuntime: runtime, retryDelay: retryDelay
        )
        await ingress.attach(coordinator)
        await ingress.activate()
        return Harness(coordinator: coordinator, runtime: runtime, port: port, ingress: ingress)
    }

    /// The lane's diagnostic events in the order they were recorded. The stream buffers what was recorded before the reader starts.
    private actor LaneEventLog {
        private(set) var events: [CodexIPCLaneEvent] = []

        func collect(_ stream: AsyncStream<CodexIPCLaneEvent>) {
            Task {
                for await event in stream {
                    await self.append(event)
                }
            }
        }

        private func append(_ event: CodexIPCLaneEvent) {
            events.append(event)
        }

        func contains(_ event: CodexIPCLaneEvent) -> Bool {
            events.contains(event)
        }
    }

    /// A rollout batch isomorphic to the output of `CodexRolloutParser`:
    /// session started + descriptor + turn started + question requested (sourceOnly).
    private func rolloutBatch() -> [AgentObservation] {
        let questionPrompt = QuestionPromptObservation(
            questions: [
                QuestionItemObservation(
                    questionKey: "test_question",
                    header: nil,
                    text: "Which build system?",
                    answerMode: .singleChoice(options: [
                        QuestionOptionObservation(
                            optionKey: "SwiftPM",
                            label: "SwiftPM (Recommended)",
                            description: nil,
                            allowsFreeform: false
                        ),
                        QuestionOptionObservation(
                            optionKey: "Xcode",
                            label: "Xcode project",
                            description: nil,
                            allowsFreeform: false
                        ),
                    ])
                )
            ]
        )
        return [
            AgentObservation(
                sessionID: sessionID, occurredAt: baseTime, observedAt: baseTime,
                evidence: .persistedRecord, payload: .session(.started)
            ),
            AgentObservation(
                sessionID: sessionID, occurredAt: baseTime, observedAt: baseTime,
                evidence: .persistedRecord,
                payload: .session(.descriptor(SessionDescriptorObservation(
                    title: "rollout session", workingDirectory: "/tmp"
                )))
            ),
            AgentObservation(
                sessionID: sessionID, occurredAt: baseTime, observedAt: baseTime,
                evidence: .persistedRecord,
                payload: .turn(
                    turnKey: "turn-1", parentTurnKey: nil,
                    observation: .started(TurnStartObservation())
                )
            ),
            AgentObservation(
                sessionID: sessionID, occurredAt: baseTime, observedAt: baseTime,
                evidence: .persistedRecord,
                payload: .activity(
                    turnKey: "turn-1",
                    observation: .userInput(UserInputActivityObservation(
                        requestKey: "call_00_question",
                        kind: .question,
                        update: .requested(.question(QuestionRequestObservation(
                            anchor: .toolActivity(key: "call_00_question"),
                            responseCapability: .sourceOnly,
                            prompt: questionPrompt
                        )))
                    ))
                )
            ),
        ]
    }

    // MARK: - Snapshot walking

    private func pendingQuestion(
        in snapshot: AgentMonitorSnapshot
    ) -> QuestionRequest? {
        if case .question(let request)? = pendingUserInput(in: snapshot)?.request {
            return request
        }
        return nil
    }

    private func pendingUserInput(
        in snapshot: AgentMonitorSnapshot
    ) -> UserInputActivity? {
        guard let presence = snapshot.presences[sessionID] else { return nil }
        for (_, turn) in presence.turns {
            for activity in turn.activityLog.activities {
                guard case .userInput(let input) = activity, input.isPending else { continue }
                return input
            }
        }
        return nil
    }

    /// Counterpart of `pendingUserInput`: find user inputs that are resolved (resolution != nil),
    /// used to observe the resolve after a successful submission.
    private func resolvedUserInput(
        in snapshot: AgentMonitorSnapshot
    ) -> UserInputActivity? {
        guard let presence = snapshot.presences[sessionID] else { return nil }
        for (_, turn) in presence.turns {
            for activity in turn.activityLog.activities {
                guard case .userInput(let input) = activity, input.resolution != nil else { continue }
                return input
            }
        }
        return nil
    }

    private func latestSnapshot(
        of coordinator: AgentMonitorCoordinator
    ) async -> AgentMonitorSnapshot? {
        let stream = await coordinator.makeSnapshotStream()
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }

    /// Poll the coordinator's latest snapshot until the predicate hits (each subscription replays latestSnapshot).
    private func pollSnapshot(
        of coordinator: AgentMonitorCoordinator,
        timeout: TimeInterval = 3,
        until predicate: @Sendable (AgentMonitorSnapshot) -> Bool
    ) async throws -> AgentMonitorSnapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let snapshot = await latestSnapshot(of: coordinator), predicate(snapshot) {
                return snapshot
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PollTimeoutError()
    }

    private struct PollTimeoutError: Error {}

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @Sendable () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PollTimeoutError()
    }
}
