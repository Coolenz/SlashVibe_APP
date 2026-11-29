import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure
@testable import SlashVibeApplication
import Testing

@Suite struct ClaudeElicitationTests {
    private let sessionID = SessionID(product: .claudeCode, productSessionID: "elicitation-test")
    private let date = Date(timeIntervalSince1970: 1_790_560_000)

    private func context() throws -> HookInvocationContext {
        try JSONDecoder().decode(HookInvocationContext.self, from: Data("""
        {"captured_at":"2026-09-28T04:00:00Z","cwd":"/tmp","parent_pid":1,"term_program":"Apple_Terminal","term_session_id":"test","bundle_identifier":"com.apple.Terminal","tty":"","tmux_pane":""}
        """.utf8))
    }

    private func decode(_ payload: Data, frame: String = "frame", mode: DeliveryMode = .fireAndForget) throws -> [AgentObservation] {
        switch ClaudeObservationAdapter.observations(
            frameID: frame, payload: payload, context: try context(), deliveryMode: mode, observedAt: date
        ) {
        case .success(let observations): return observations
        case .failure(let rejection):
            throw NSError(domain: "ClaudeElicitationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: rejection.reason])
        }
    }

    private func payload(event: String = "Elicitation", mode: String? = "form", server: String = "probe", id: String? = nil, action: String = "accept") throws -> Data {
        var fields: [String: Any] = [
            "hook_event_name": event, "session_id": sessionID.productSessionID,
            "prompt_id": "turn", "mcp_server_name": server, "action": action,
            "url": "https://example.com/?secret=do-not-display",
            "content": ["password": "do-not-display"],
            "requested_schema": ["properties": ["password": ["type": "string"]]]
        ]
        fields["mode"] = mode
        fields["elicitation_id"] = id
        return try JSONSerialization.data(withJSONObject: fields)
    }

    @Test func realSixPairsAppearAndCloseIncludingRepeatedFormInOneTurn() throws {
        let file = AgentMonitoringFixturePaths.claudeHookFixturesDir
            .appendingPathComponent("session-02bbd732-a9f2-4d8b-8d28-9704f714d249.payloads.jsonl")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        var registry = AgentPresenceIndex()
        var tracker = HookElicitationPairer()
        var requestKeys = Set<String>()
        var coverage = Set<String>()
        var receivedRequests = 0

        for (index, line) in lines.enumerated() {
            let data = Data(line.utf8)
            let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let event = try #require(fields["hook_event_name"] as? String)
            guard ["SessionStart", "UserPromptSubmit", "Elicitation", "ElicitationResult", "Stop", "SessionEnd"].contains(event) else { continue }
            let frame = "fixture-\(index)"
            let observations = tracker.apply(try decode(data, frame: frame), frameID: frame)
            for observation in observations {
                registry = AgentObservationReducer.reduce(observation, in: registry).registry
            }
            let id = SessionID(product: .claudeCode, productSessionID: try #require(fields["session_id"] as? String))
            let pending = registry.presentPresences[id]?.inputInbox.pendingUserActions ?? []
            if event == "Elicitation" {
                let request = try #require(pending.first)
                #expect(pending.count == 1)
                #expect(request.responseCapability == .sourceOnly)
                #expect(request.prompt.destination == .mainWindow)
                #expect(request.prompt.detail == nil)
                #expect(request.prompt.message == "MCP needs your attention.")
                #expect(requestKeys.insert(request.id.requestKey).inserted)
                receivedRequests += 1
            } else if event == "ElicitationResult" {
                #expect(pending.isEmpty)
                coverage.insert("\(fields["mode"] as! String)/\(fields["action"] as! String)")
            }
        }
        #expect(receivedRequests == 6)
        #expect(coverage == Set(["form/accept", "form/decline", "form/cancel", "url/accept", "url/decline", "url/cancel"]))
    }

    @Test func overlappingFormsCoalesceAndDuplicateFrameDoesNotKeepReminderAlive() throws {
        var tracker = HookElicitationPairer()
        let request = try decode(payload())
        let result = try decode(payload(event: "ElicitationResult"))
        let first = tracker.apply(request, frameID: "first")
        #expect(first.count == 1)
        #expect(tracker.apply(request, frameID: "first").isEmpty)
        #expect(tracker.apply(request, frameID: "second").isEmpty)
        #expect(tracker.apply(result, frameID: "result-first").isEmpty)
        #expect(tracker.apply(result, frameID: "result-first").isEmpty)
        let closed = tracker.apply(result, frameID: "result-second")
        #expect(closed.count == 1)
        #expect(tracker.apply(result, frameID: "orphan-result").isEmpty)
        let next = tracker.apply(request, frameID: "third")
        #expect(next.count == 1)
        #expect(first != next)
    }

    @Test func formGroupsAreSeparateByServiceAndTerminalClearsPendingCounts() throws {
        var tracker = HookElicitationPairer()
        let a = try decode(payload())
        let b = try decode(payload(server: "other"))
        #expect(tracker.apply(a, frameID: "a1").count == 1)
        #expect(tracker.apply(a, frameID: "a2").isEmpty)
        #expect(tracker.apply(b, frameID: "b1").count == 1)
        #expect(tracker.apply(try decode(payload(event: "ElicitationResult", server: "other")), frameID: "b-result").count == 1)
        let terminal = AgentObservation(
            sessionID: sessionID, occurredAt: date, observedAt: date, evidence: .directEvent,
            payload: .turn(turnKey: "turn", parentTurnKey: nil, observation: .completed(TurnCompletionObservation()))
        )
        _ = tracker.apply([terminal], frameID: "stop")
        #expect(tracker.apply(a, frameID: "new-batch").count == 1)
        #expect(tracker.apply(try decode(payload(event: "ElicitationResult")), frameID: "new-result").count == 1)
    }

    @Test func bothModesStaySourceOnlyEvenOnBlockingDeliveryAndDoNotExposePayloadDetails() throws {
        for mode in ["form", "url"] {
            let observations = try decode(payload(mode: mode, id: "native-id"), mode: .blocking)
            guard case .activity(_, .userInput(let input)) = observations.first?.payload,
                  case .requested(.userAction(let request)) = input.update else {
                Issue.record("expected a userAction reminder")
                continue
            }
            #expect(request.responseCapability == .sourceOnly)
            #expect(request.prompt.destination == .mainWindow)
            #expect(request.prompt.detail == nil)
            #expect(!request.prompt.message.contains("do-not-display"))
        }
    }

    @Test func omittedModeUsesFormWhileUnsupportedModeAndMalformedResultAreRejected() throws {
        #expect(try decode(payload(mode: nil)).count == 1)
        #expect(throws: (any Error).self) { try decode(payload(mode: "unknown")) }
        #expect(throws: (any Error).self) { try decode(payload(mode: "url")) }
        #expect(throws: (any Error).self) { try decode(payload(server: "")) }
        #expect(throws: (any Error).self) { try decode(payload(event: "ElicitationResult", action: "unknown")) }
    }

    @Test func productionIngressShowsRepeatedRemindersWithoutWritingAResponse() async throws {
        let transport = HookTransportProbe()
        let runtime = AgentWritebackCoordinator(transport: transport, codexIpc: CodexIPCReplyPortSpy())
        let coordinator = AgentMonitorCoordinator(
            drainPort: runtime, completionPort: CompletionJumpPortSpy(),
            writebackPort: runtime, jumpPort: CompletionJumpPortSpy()
        )
        let ingress = AgentMonitorBridgeIngress(
            routeRuntime: runtime,
            lanes: [.claudeCode: HookLaneConfiguration(
                adapter: ClaudeObservationAdapter.self,
                pairingMechanisms: [.toolPermission, .elicitationBatch]
            )]
        )
        await ingress.attach(coordinator)
        await ingress.attach(transport)
        await coordinator.ingest([AgentObservation(
            sessionID: sessionID, occurredAt: date, observedAt: date, evidence: .directEvent,
            payload: .turn(turnKey: "turn", parentTurnKey: nil, observation: .started(TurnStartObservation()))
        )])
        var ids = Set<UserInputID>()
        do {
            for index in 0..<2 {
                for event in ["Elicitation", "ElicitationResult"] {
                    transport.emit(HookIngestFrame(
                        provider: .claudeCode, frameID: "\(index)-\(event)",
                        payload: try payload(event: event), context: try context(),
                        deliveryMode: .fireAndForget, observedAt: date
                    ), on: HookTransportConnectionID())
                    let expected = event == "Elicitation" ? 1 : 0
                    let deadline = Date().addingTimeInterval(3)
                    while await coordinator.latestSnapshot()?.presences[sessionID]?.inputInbox.pendingUserActions.count != expected,
                          Date() < deadline {
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    let pending = await coordinator.latestSnapshot()?.presences[sessionID]?.inputInbox.pendingUserActions
                    #expect(pending?.count == expected)
                    if let request = pending?.first {
                        #expect(ids.insert(request.id).inserted)
                        #expect(request.responseCapability == .sourceOnly)
                        #expect(request.prompt.destination == .mainWindow)
                    }
                }
            }
        } catch {
            await ingress.shutdown()
            throw error
        }
        #expect(ids.count == 2)
        #expect(await transport.responses.isEmpty)
        await ingress.shutdown()
    }
}
