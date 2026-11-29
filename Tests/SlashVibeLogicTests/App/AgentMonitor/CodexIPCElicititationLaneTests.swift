import Foundation
import SlashVibeDomain
import SlashVibeApplication
@testable import SlashVibeInfrastructure
import Testing

/// Parsing and ingestion regression tests for the MCP elicitation lane (C08 tool approval + C09 form).
///
/// The fixture shapes come from a real-device capture: verbatim params of the form node and the `mcp_tool_call` approval node.
/// Coverage: classification rules (kind marker first, then schema empty/non-empty, not by method name),
/// persist filtering of always, ignore-family reason, malformed discards the whole item; lane-side card creation,
/// approval write-back (allow once / session tier), dismissal default action, card closing when the snapshot disappears.
@Suite struct CodexIPCElicititationLaneTests {

    private let conversation = "elicitation-conversation"
    private let sessionID = SessionID(product: .codex, productSessionID: "elicitation-conversation")

    // MARK: - Parser classification

    private func parse(_ nodes: [[String: Any]]) -> CodexIPCElicititationParser.Output? {
        CodexIPCElicititationParser.parse(
            snapshot: CodexIPCSnapshotParser.parse(conversationID: conversation, requests: nodes),
            epoch: "g:o"
        )
    }

    private func node(id: Int, params: [String: Any]) -> [String: Any] {
        ["method": "mcpServer/elicitation/request", "id": id, "params": params]
    }

    /// Verified shape of c09-persistA: `_meta.codex_approval_kind=mcp_tool_call` + two persist tiers.
    private var toolCallParams: [String: Any] {
        [
            "threadId": conversation,
            "turnId": "turn-1",
            "serverName": "sv_elicitation_probe",
            "mode": "form",
            "message": "Allow the sv_elicitation_probe MCP server to run tool \"ask_via_form\"?",
            "requestedSchema": ["type": "object", "properties": [:] as [String: Any]],
            "_meta": [
                "codex_approval_kind": "mcp_tool_call",
                "persist": ["session", "always"],
                "tool_params_display": [
                    ["name": "topic", "value": "persist-session", "display_name": "topic"]
                ],
            ] as [String: Any],
        ]
    }

    /// Verified shape of c09-step1: form with fields (_meta is null).
    private var formParams: [String: Any] {
        [
            "threadId": conversation,
            "turnId": "turn-1",
            "serverName": "sv_elicitation_probe",
            "mode": "form",
            "message": "\u{8BF7}\u{586B}\u{5199}\u{8FD9}\u{4EFD}\u{6D4B}\u{8BD5}\u{8868}\u{5355}\u{FF1A}\u{57CE}\u{5E02}\u{4E0E}\u{5907}\u{6CE8}",  // Chinese: "Please fill in this test form: city and notes" (verbatim fixture)
            "requestedSchema": [
                "type": "object",
                "properties": [
                    "city": ["type": "string"],
                    "note": ["type": "string"],
                ] as [String: Any],
                "required": ["city"],
            ] as [String: Any],
        ]
    }

    /// Verified shape (browser-use `access_browser_origin`): persist is a bare string,
    /// `_meta` carries structured tool_name/origin, tool_params_display is empty.
    private var browserUseParams: [String: Any] {
        [
            "threadId": conversation,
            "turnId": "turn-1",
            "serverName": "cua_repl",
            "mode": "form",
            "message": "Allow Browser use to access https://www.baidu.com?",
            "requestedSchema": ["type": "object", "properties": [:] as [String: Any]],
            "_meta": [
                "codex_approval_kind": "mcp_tool_call",
                "persist": "always",
                "tool_name": "access_browser_origin",
                "connector_id": "browser-use",
                "origin": "https://www.baidu.com",
                "tool_params": ["origin": "https://www.baidu.com"],
                "tool_params_display": [] as [[String: Any]],
            ] as [String: Any],
        ]
    }

    @Test func parserClassifiesMcpToolApproval() throws {
        let output = try #require(parse([node(id: 6, params: toolCallParams)]))
        #expect(output.consumed == 1)
        #expect(output.ignored.isEmpty)
        let entry = try #require(output.pending.first)
        #expect(entry.route.method == .elicitation)
        #expect(entry.turnKey == "turn-1")
        #expect(entry.serverName == "sv_elicitation_probe")
        guard case .mcpToolApproval(let prompt, let persistence) = entry.content else {
            Issue.record("expected mcpToolApproval, got \(entry.content)")
            return
        }
        // Pure message shown directly: no tool name extracted, operation is always `.described(message)`.
        #expect(prompt.operation == .described("Allow the sv_elicitation_probe MCP server to run tool \"ask_via_form\"?"))
        #expect(persistence == [.session])
    }

    @Test func parserNormalizesStringPersistAlwaysDeclaration() throws {
        // persist bare string "always" → empty tiers (always does not enter the island, no session button).
        let output = try #require(parse([node(id: 10, params: browserUseParams)]))
        guard case .mcpToolApproval(let prompt, let persistence)? = output.pending.first?.content else {
            Issue.record("expected mcpToolApproval")
            return
        }
        #expect(persistence == [])
        // Pure message shown directly (no tool name extraction).
        #expect(prompt.operation == .described("Allow Browser use to access https://www.baidu.com?"))
    }

    @Test func parserClassifiesFormAsUserAction() throws {
        let output = try #require(parse([node(id: 53, params: formParams)]))
        let entry = try #require(output.pending.first)
        guard case .userAction(let prompt) = entry.content else {
            Issue.record("expected userAction, got \(entry.content)")
            return
        }
        #expect(prompt.destination == .mainWindow)
        #expect(prompt.message == "\u{8BF7}\u{586B}\u{5199}\u{8FD9}\u{4EFD}\u{6D4B}\u{8BD5}\u{8868}\u{5355}\u{FF1A}\u{57CE}\u{5E02}\u{4E0E}\u{5907}\u{6CE8}")  // Chinese: same fixture message
        #expect(prompt.detail == "city, note")
    }

    @Test func parserIgnoresUrlAndUnknownModes() throws {
        let urlParams: [String: Any] = [
            "threadId": conversation, "turnId": "turn-1", "serverName": "demo",
            "mode": "url", "url": "https://example.com/auth", "elicitationId": "e-1",
        ]
        let unknownParams: [String: Any] = [
            "threadId": conversation, "turnId": "turn-1", "serverName": "demo",
            "mode": "browserAuth", "message": "x",
        ]
        let output = try #require(parse([
            node(id: 1, params: urlParams),
            node(id: 2, params: unknownParams),
            node(id: 3, params: formParams),
        ]))
        #expect(output.pending.count == 1)
        #expect(output.consumed == 3)
        #expect(output.ignored.map(\.reason).contains("url action not integrated (C10)"))
        #expect(output.ignored.map(\.reason).contains { $0.hasPrefix("unknown elicitation mode") })
    }

    @Test func parserInvalidatesListOnMalformedNode() {
        var params = formParams
        params["serverName"] = ""
        #expect(parse([node(id: 1, params: params)]) == nil)

        var foreignThread = formParams
        foreignThread["threadId"] = "other-conversation"
        #expect(parse([node(id: 2, params: foreignThread)]) == nil)
    }

    // MARK: - Lane (card creation / write-back / card closing)

    private func harness() async -> (AgentMonitorCoordinator, CodexIPCApprovalIngress, ElicitationPortSpy) {
        let port = ElicitationPortSpy()
        let runtime = AgentWritebackCoordinator(
            transport: HookTransportSpy(), codexIpc: CodexIPCReplyPortSpy(), codexApprovals: port)
        let coordinator = AgentMonitorCoordinator(
            drainPort: runtime, completionPort: CompletionJumpPortSpy(),
            writebackPort: runtime, jumpPort: CompletionJumpPortSpy())
        let now = Date().addingTimeInterval(-1)
        await coordinator.ingest([
            AgentObservation(sessionID: sessionID, occurredAt: now, observedAt: now, evidence: .directEvent, payload: .session(.started)),
            AgentObservation(sessionID: sessionID, occurredAt: now, observedAt: now, evidence: .directEvent,
                payload: .turn(turnKey: "turn", parentTurnKey: nil, observation: .started(TurnStartObservation()))),
        ])
        let ingress = CodexIPCApprovalIngress(port: port, routeRuntime: runtime)
        await ingress.attach(coordinator)
        await ingress.activate()
        return (coordinator, ingress, port)
    }

    private func toolCallEntry(id: Int) -> CodexIPCPendingElicitation {
        CodexIPCPendingElicitation(
            route: CodexIPCApprovalRoute(
                conversationID: conversation, requestID: .int(id), method: .elicitation, epoch: "original"),
            turnKey: "turn",
            serverName: "sv_elicitation_probe",
            content: .mcpToolApproval(
                prompt: ApprovalPrompt(
                    operation: .described("Allow the sv_elicitation_probe MCP server to run tool \"ask_via_form\"?")),
                availablePersistence: [.session]
            )
        )
    }

    private func formEntry(id: Int) -> CodexIPCPendingElicitation {
        CodexIPCPendingElicitation(
            route: CodexIPCApprovalRoute(
                conversationID: conversation, requestID: .int(id), method: .elicitation, epoch: "original"),
            turnKey: "turn",
            serverName: "sv_elicitation_probe",
            content: .userAction(
                prompt: UserActionPrompt(message: "Fill in form", detail: "city, note", destination: .mainWindow))
        )
    }

    @Test func elicitationBuildsApprovalAndUserActionCards() async throws {
        let (coordinator, ingress, port) = await harness()
        try await wait { await port.followed.count == 1 }
        await port.emit(.synchronized(
            conversationID: conversation,
            requests: [],
            elicitations: [toolCallEntry(id: 6), formEntry(id: 53)]
        ))
        try await wait { await inputs(coordinator).count == 2 }

        let snapshot = try #require(await coordinator.latestSnapshot())
        let presence = try #require(snapshot.presences[sessionID])
        let approval = try #require(presence.inputInbox.pendingApprovals.first)
        #expect(approval.responseCapability == .writeBack)
        #expect(approval.resolutionAuthority == .source)
        #expect(approval.availablePersistence == [.session])
        #expect(approval.prompt.operation == .described("Allow the sv_elicitation_probe MCP server to run tool \"ask_via_form\"?"))
        let userAction = try #require(presence.inputInbox.pendingUserActions.first)
        #expect(userAction.responseCapability == .dismissOnly)
        #expect(userAction.server == "sv_elicitation_probe")
        await ingress.shutdown()
    }

    @Test func approveSubmitsOnceAndSessionPersistenceDistinctly() async throws {
        let (coordinator, ingress, port) = await harness()
        try await wait { await port.followed.count == 1 }
        await port.emit(.synchronized(
            conversationID: conversation,
            requests: [],
            elicitations: [toolCallEntry(id: 6), toolCallEntry(id: 8)]
        ))
        try await wait { await inputs(coordinator).count == 2 }
        let snapshot = try #require(await coordinator.latestSnapshot())
        let presence = try #require(snapshot.presences[sessionID])
        let approvals = presence.inputInbox.pendingApprovals
        #expect(approvals.count == 2)

        // Allow once: persistence is not carried
        try await coordinator.submit(try ApprovalSubmission(request: approvals[0], decision: .approve))
        #expect(await port.elicitationApprovals == 1)
        #expect(await port.lastElicitationPersistence == nil)
        // session tier: persistence goes with the envelope
        try await coordinator.submit(
            try ApprovalSubmission(request: approvals[1], decision: .approve, persistence: .session)
        )
        #expect(await port.elicitationApprovals == 2)
        #expect(await port.lastElicitationPersistence == .session)
        await ingress.shutdown()
    }

    @Test func dismissalSubmitsDefaultActionAndResolvesCard() async throws {
        let (coordinator, ingress, port) = await harness()
        try await wait { await port.followed.count == 1 }
        await port.emit(.synchronized(
            conversationID: conversation, requests: [], elicitations: [formEntry(id: 53)]
        ))
        try await wait { await inputs(coordinator).count == 1 }
        let snapshot = try #require(await coordinator.latestSnapshot())
        let userAction = try #require(snapshot.presences[sessionID]?.inputInbox.pendingUserActions.first)

        try await coordinator.submitUserActionDismissal(userAction)
        #expect(await port.dismissalSubmissions == 1)
        #expect(await port.lastDismissalAction == .decline)
        try await wait { await inputs(coordinator).first?.isPending == false }
        guard case .userActionDismissed(.decline, _)? = await inputs(coordinator).first?.resolution else {
            Issue.record("expected optimistic userActionDismissed resolution")
            return
        }
        await ingress.shutdown()
    }

    @Test func snapshotRemovalClosesElicitationsAtSource() async throws {
        let (coordinator, ingress, port) = await harness()
        try await wait { await port.followed.count == 1 }
        await port.emit(.synchronized(
            conversationID: conversation,
            requests: [],
            elicitations: [toolCallEntry(id: 6), formEntry(id: 53)]
        ))
        try await wait { await inputs(coordinator).count == 2 }
        await port.emit(.synchronized(conversationID: conversation, requests: [], elicitations: []))
        try await wait {
            await inputs(coordinator).count { $0.isPending } == 0
        }
        for input in await inputs(coordinator) {
            guard case .resolvedAtSource = input.resolution else {
                Issue.record("expected resolvedAtSource, got \(String(describing: input.resolution))")
                return
            }
        }
        await ingress.shutdown()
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

actor ElicitationPortSpy: CodexIPCApprovalPort {
    let approvalEvents: AsyncStream<CodexIPCApprovalEvent>
    private let continuation: AsyncStream<CodexIPCApprovalEvent>.Continuation
    private(set) var followed: Set<String> = []
    private(set) var elicitationApprovals = 0
    private(set) var dismissalSubmissions = 0
    private(set) var lastElicitationPersistence: ApprovalPersistence?
    private(set) var lastDismissalAction: UserActionDismissal.Action?

    init() {
        (approvalEvents, continuation) = AsyncStream.makeStream(of: CodexIPCApprovalEvent.self)
    }
    func emit(_ event: CodexIPCApprovalEvent) { continuation.yield(event) }
    func followApprovals(conversationID: String) { followed.insert(conversationID) }
    func unfollowApprovals(conversationID: String) { followed.remove(conversationID) }
    func submitApproval(
        route: CodexIPCApprovalRoute, decision: ApprovalDecision
    ) throws(CodexIPCApprovalError) {}
    func submitElicitationApproval(
        route: CodexIPCApprovalRoute,
        decision: ApprovalDecision,
        persistence: ApprovalPersistence?
    ) throws(CodexIPCApprovalError) {
        elicitationApprovals += 1
        lastElicitationPersistence = persistence
    }
    func submitElicitationDismissal(
        route: CodexIPCApprovalRoute,
        action: UserActionDismissal.Action
    ) throws(CodexIPCApprovalError) {
        dismissalSubmissions += 1
        lastDismissalAction = action
    }
}
