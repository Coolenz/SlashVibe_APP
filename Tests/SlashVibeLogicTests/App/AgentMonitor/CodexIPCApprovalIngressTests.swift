import Foundation
import SlashVibeDomain
import SlashVibeApplication
import Testing

@Suite struct CodexIPCApprovalIngressTests {
    private let sessionID = SessionID(product: .codex, productSessionID: "native-conversation")

    @Test func subscribesWithoutQuestionsAndExternalResolutionClosesOnlyThatRequest() async throws {
        let (coordinator, ingress, port) = await harness()
        try await wait { await port.followed == [sessionID.productSessionID] }
        await port.emit(.synchronized(conversationID: sessionID.productSessionID, requests: [pending(.int(7)), pending(.string("7"))], elicitations: []))
        try await wait { await inputs(coordinator).filter(\.isPending).count == 2 }
        await port.emit(.synchronized(conversationID: sessionID.productSessionID, requests: [pending(.string("7"))], elicitations: []))
        try await wait { await inputs(coordinator).filter(\.isPending).count == 1 }
        #expect(await port.submissions == 0)
        let resolved = try #require(await inputs(coordinator).first { !$0.isPending })
        if case .resolvedAtSource = resolved.resolution {} else { Issue.record("expected source resolution") }
        await ingress.shutdown()
    }

    /// Production startup order: ingress starts first (registry empty), and active-turn sessions arrive afterwards.
    /// The subscription must be established driven by later snapshots and must not depend on sessions already existing at start time.
    @Test func subscribesWhenActiveSessionAppearsAfterStart() async throws {
        let port = NativeApprovalPortSpy()
        let runtime = AgentWritebackCoordinator(
            transport: HookTransportSpy(), codexIpc: CodexIPCReplyPortSpy(), codexApprovals: port)
        let coordinator = AgentMonitorCoordinator(
            drainPort: runtime, completionPort: CompletionJumpPortSpy(),
            writebackPort: runtime, jumpPort: CompletionJumpPortSpy())
        let ingress = CodexIPCApprovalIngress(port: port, routeRuntime: runtime)
        await ingress.attach(coordinator)
        await ingress.activate()
        #expect(await port.followed.isEmpty)

        let now = Date().addingTimeInterval(-1)
        await coordinator.ingest([
            AgentObservation(sessionID: sessionID, occurredAt: now, observedAt: now, evidence: .directEvent, payload: .session(.started)),
            AgentObservation(sessionID: sessionID, occurredAt: now, observedAt: now, evidence: .directEvent,
                payload: .turn(turnKey: "turn", parentTurnKey: nil, observation: .started(TurnStartObservation()))),
        ])

        try await wait { await port.followed == [sessionID.productSessionID] }
        await ingress.shutdown()
    }

    @Test func nativeApprovalWaitsForSourceEvenAfterSubmissionOrToolEnd() async throws {
        let (coordinator, ingress, port) = await harness()
        try await wait { await port.followed.count == 1 }
        await port.emit(.synchronized(conversationID: sessionID.productSessionID, requests: [pending(.int(7))], elicitations: []))
        try await wait { await inputs(coordinator).count == 1 }
        let input = try #require(await inputs(coordinator).first)
        guard case .approval(let request) = input.request else { Issue.record("approval missing"); return }
        let submission = try ApprovalSubmission(request: request, decision: .approve)
        try await coordinator.submit(submission)
        await #expect(throws: UserInputWritebackError.routeUnavailable) { try await coordinator.submit(submission) }
        #expect(await port.submissions == 1)
        let now = Date()
        await coordinator.ingest([
            AgentObservation(sessionID: sessionID, occurredAt: now, observedAt: now, evidence: .directEvent,
                payload: .activity(turnKey: "turn", observation: .tool(ToolActivityObservation(activityKey: "tool", update: .started(operation: .shell(command: "echo hi")))))),
            AgentObservation(sessionID: sessionID, occurredAt: now, observedAt: now, evidence: .directEvent,
                payload: .activity(turnKey: "turn", observation: .tool(ToolActivityObservation(activityKey: "tool", update: .ended))))
        ])
        #expect(await inputs(coordinator).first?.isPending == true)
        await port.emit(.synchronized(conversationID: sessionID.productSessionID, requests: [], elicitations: []))
        try await wait { await inputs(coordinator).first?.isPending == false }
        await ingress.shutdown()
    }

    @Test func uncertainSubmissionAndReconnectNeverEnableAutomaticResubmit() async throws {
        let (coordinator, ingress, port) = await harness()
        try await wait { await port.followed.count == 1 }
        await port.emit(.synchronized(conversationID: sessionID.productSessionID, requests: [pending(.int(1))], elicitations: []))
        try await wait { await inputs(coordinator).count == 1 }
        let input = try #require(await inputs(coordinator).first)
        guard case .approval(let request) = input.request else { Issue.record("approval missing"); return }
        let submission = try ApprovalSubmission(request: request, decision: .deny)
        await port.setError(.outcomeUnknown)
        await #expect(throws: UserInputWritebackError.routeUnavailable) { try await coordinator.submit(submission) }
        await port.emit(.invalidated(conversationID: sessionID.productSessionID))
        await port.emit(.synchronized(conversationID: sessionID.productSessionID, requests: [pending(.int(1), epoch: "new")], elicitations: []))
        try await wait {
            guard case .approval(let value)? = await inputs(coordinator).first?.request else { return false }
            return value.responseCapability == .sourceOnly
        }
        #expect(await inputs(coordinator).first?.isPending == true)
        await #expect(throws: UserInputWritebackError.routeUnavailable) { try await coordinator.submit(submission) }
        #expect(await port.submissions == 1)
        await ingress.shutdown()
    }

    private func pending(_ id: CodexIPCRequestID, epoch: String = "original") -> CodexIPCPendingApproval {
        CodexIPCPendingApproval(
            route: CodexIPCApprovalRoute(conversationID: sessionID.productSessionID, requestID: id, method: .command, epoch: epoch),
            turnKey: "turn", toolActivityKey: "tool", prompt: ApprovalPrompt(operation: .shell(command: "echo hi")), responseCapability: .writeBack
        )
    }

    private func harness() async -> (AgentMonitorCoordinator, CodexIPCApprovalIngress, NativeApprovalPortSpy) {
        let port = NativeApprovalPortSpy()
        let runtime = AgentWritebackCoordinator(transport: HookTransportSpy(), codexIpc: CodexIPCReplyPortSpy(), codexApprovals: port)
        let coordinator = AgentMonitorCoordinator(drainPort: runtime, completionPort: CompletionJumpPortSpy(), writebackPort: runtime, jumpPort: CompletionJumpPortSpy())
        let now = Date().addingTimeInterval(-1)
        await coordinator.ingest([
            AgentObservation(sessionID: sessionID, occurredAt: now, observedAt: now, evidence: .directEvent, payload: .session(.started)),
            AgentObservation(sessionID: sessionID, occurredAt: now, observedAt: now, evidence: .directEvent,
                payload: .turn(turnKey: "turn", parentTurnKey: nil, observation: .started(TurnStartObservation())))
        ])
        let ingress = CodexIPCApprovalIngress(port: port, routeRuntime: runtime)
        await ingress.attach(coordinator)
        await ingress.activate()
        return (coordinator, ingress, port)
    }

    private func inputs(_ coordinator: AgentMonitorCoordinator) async -> [UserInputActivity] {
        let snapshot = await coordinator.latestSnapshot()
        return snapshot?.presences[sessionID]?.turns.values.flatMap { turn in
            turn.activityLog.activities.compactMap { activity in
                if case .userInput(let input) = activity { return input }
                return nil
            }
        } ?? []
    }

    private func wait(_ condition: () async -> Bool) async throws {
        let until = Date().addingTimeInterval(3)
        while Date() < until {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Timeout()
    }
    private struct Timeout: Error {}
}

actor NativeApprovalPortSpy: CodexIPCApprovalPort {
    let approvalEvents: AsyncStream<CodexIPCApprovalEvent>
    private let continuation: AsyncStream<CodexIPCApprovalEvent>.Continuation
    private(set) var followed: Set<String> = []
    private(set) var submissions = 0
    private(set) var elicitationApprovals = 0
    private(set) var dismissalSubmissions = 0
    private(set) var lastElicitationPersistence: ApprovalPersistence?
    private(set) var lastDismissalAction: UserActionDismissal.Action?
    private var error: CodexIPCApprovalError?

    init() {
        (approvalEvents, continuation) = AsyncStream.makeStream(of: CodexIPCApprovalEvent.self)
    }
    func emit(_ event: CodexIPCApprovalEvent) { continuation.yield(event) }
    func setError(_ error: CodexIPCApprovalError) { self.error = error }
    func followApprovals(conversationID: String) { followed.insert(conversationID) }
    func unfollowApprovals(conversationID: String) { followed.remove(conversationID) }
    func submitApproval(route: CodexIPCApprovalRoute, decision: ApprovalDecision) throws(CodexIPCApprovalError) {
        submissions += 1
        if let error { throw error }
    }
    func submitElicitationApproval(
        route: CodexIPCApprovalRoute,
        decision: ApprovalDecision,
        persistence: ApprovalPersistence?
    ) throws(CodexIPCApprovalError) {
        elicitationApprovals += 1
        lastElicitationPersistence = persistence
        if let error { throw error }
    }
    func submitElicitationDismissal(
        route: CodexIPCApprovalRoute,
        action: UserActionDismissal.Action
    ) throws(CodexIPCApprovalError) {
        dismissalSubmissions += 1
        lastDismissalAction = action
        if let error { throw error }
    }
}
