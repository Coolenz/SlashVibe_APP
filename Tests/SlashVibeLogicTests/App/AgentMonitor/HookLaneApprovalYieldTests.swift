import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeApplication
import SlashVibeInfrastructure
import Testing

/// hook lane yield end to end: a blocking PermissionRequest arrives →
/// ingress decides by session attribution (`surface != .cli`; unknown is treated as GUI, the safer side) or
/// `approvalsAutoDecided` → degrades to sourceOnly + registers no route + closes the connection
/// (relay's empty stdout = no decision, codex falls back to its own flow) + yield event (surface is logged).
/// CLI manual / claude / fireAndForget all keep today's behavior (zero-regression guard).
@Suite struct HookLaneApprovalYieldTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "conv-1")
    private let claudeSessionID = SessionID(product: .claudeCode, productSessionID: "claude-1")
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    // MARK: - Yield hit

    /// The two sources of the auto-adjudication tier (autoAll / the auto_review exception tier) take the same yield path.
    enum AutoDecidedSource: Sendable, CaseIterable {
        case autoAll
        case autoReviewInExceptions

        var policy: SessionObservation {
            switch self {
            case .autoAll:
                return .approvalPolicy(
                    .autoAll,
                    raw: RawApprovalPolicy(approvalPolicy: "never", sandboxPolicy: "danger-full-access"),
                    reviewer: .unknown
                )
            case .autoReviewInExceptions:
                return .approvalPolicy(
                    .autoWithExceptions,
                    raw: RawApprovalPolicy(approvalPolicy: "on-request", sandboxPolicy: "workspace-write"),
                    reviewer: .autoReview
                )
            }
        }
    }

    @Test(arguments: AutoDecidedSource.allCases)
    func autoDecidedCliSessionYieldsBlockingApproval(source: AutoDecidedSource) async throws {
        let harness = await makeHarness()
        await seedCodexSession(in: harness.coordinator, policy: source.policy)

        let connection = HookTransportConnectionID()
        harness.probe.emit(codexPermissionFrame(), on: connection)

        try await waitUntil { await harness.probe.closed == [connection] }
        let snapshot = await harness.coordinator.latestSnapshot()
        #expect(snapshot?.presences[sessionID]?.approvalsAutoDecided == true)

        // Yield = close the connection without writing a response; the card on the island is sourceOnly (no submit entry).
        try await waitUntil { await harness.probe.closed == [connection] }
        #expect(await harness.probe.responses.isEmpty)

        #expect(pendingApproval(in: snapshot) == nil)

        try await waitUntil { harness.yieldEvents.all.count == 1 }
        let event = try #require(harness.yieldEvents.all.first)
        #expect(event.sessionID == sessionID)
        #expect(event.requestKeys == ["unbound:codex-perm-1"])
        // Auto-decision yield (CLI session): surface records the attribution faithfully.
        #expect(event.surface == .cli)
    }

    // MARK: - Zero-regression guards

    /// Sessions that will not be auto-adjudicated keep their writeBack card: the human-approval tier, tier unreadable (rollout not reached /
    /// unmappable), and CLI sessions even when the hook frame carries a GUI bundle (frame-level sniffing is retired,
    /// terminal ownership decides). The first two rows must register a route — the submitted write-back must reach the transport.
    enum KeepsWriteBackCard: Sendable, CaseIterable {
        case humanReview
        case unknownPolicy
        case cliWithDesktopBundleContext

        var policy: SessionObservation? {
            switch self {
            case .humanReview:
                return .approvalPolicy(
                    .askAlways,
                    raw: RawApprovalPolicy(approvalPolicy: "untrusted", sandboxPolicy: "read-only"),
                    reviewer: .user
                )
            case .unknownPolicy, .cliWithDesktopBundleContext:
                return nil
            }
        }

        var desktopContext: Bool {
            if case .cliWithDesktopBundleContext = self { return true }
            return false
        }
    }

    @Test(arguments: KeepsWriteBackCard.allCases)
    func cliSessionKeepsWriteBackCard(row: KeepsWriteBackCard) async throws {
        let harness = await makeHarness()
        await seedCodexSession(in: harness.coordinator, policy: row.policy)

        let connection = HookTransportConnectionID()
        harness.probe.emit(codexPermissionFrame(desktop: row.desktopContext), on: connection)

        // Today's behavior: writeBack route registered, connection kept alive, no yield event.
        let snapshot = try await pollSnapshot(of: harness.coordinator) { snapshot in
            self.pendingApproval(in: snapshot)?.responseCapability == .writeBack
        }
        #expect(await harness.probe.closed.isEmpty)
        #expect(harness.yieldEvents.all.isEmpty)

        if case .humanReview = row {
            let approval = try #require(pendingApproval(in: snapshot))
            try await harness.coordinator.submit(
                ApprovalSubmission(request: approval, decision: .approve)
            )
            #expect(await harness.probe.responses.count == 1)
            #expect(harness.yieldEvents.all.isEmpty)
        }
    }

    @Test func claudeBypassPermissionsSessionDoesNotYield() async throws {
        // Yield scope is codex only: claude does not yield even with approvalsAutoDecided.
        let harness = await makeHarness()
        await seedClaudeSession(in: harness.coordinator)

        let connection = HookTransportConnectionID()
        harness.probe.emit(claudePermissionFrame(), on: connection)

        let snapshot = try await pollSnapshot(of: harness.coordinator) { snapshot in
            snapshot.presences[claudeSessionID]?.approvalMode == .autoAll
        }
        #expect(snapshot.presences[claudeSessionID]?.approvalsAutoDecided == true)
        _ = try await pollSnapshot(of: harness.coordinator) { snapshot in
            self.pendingApproval(in: snapshot, sessionID: self.claudeSessionID)?.responseCapability == .writeBack
        }
        #expect(await harness.probe.closed.isEmpty)
        #expect(harness.yieldEvents.all.isEmpty)
    }

    @Test func fireAndForgetApprovalDoesNotCloseConnection() async throws {
        // A non-blocking frame is sourceOnly by nature (no write-back expectation), no connection to yield, and close is not triggered.
        let harness = await makeHarness()
        await seedCodexSession(
            in: harness.coordinator,
            policy: .approvalPolicy(
                .autoAll,
                raw: RawApprovalPolicy(approvalPolicy: "never", sandboxPolicy: "danger-full-access"),
                reviewer: .unknown
            )
        )

        let connection = HookTransportConnectionID()
        harness.probe.emit(
            codexPermissionFrame(frameID: "codex-perm-ff", deliveryMode: .fireAndForget),
            on: connection
        )

        try await Task.sleep(for: .milliseconds(150))
        #expect(pendingApproval(in: await harness.coordinator.latestSnapshot()) == nil)
        #expect(await harness.probe.closed.isEmpty)
        #expect(harness.yieldEvents.all.isEmpty)
    }

    /// A duplicate blocking frame whose write-back request is already bound to another live connection
    /// must release its own relay: the connection holding the route answers; the duplicate is not left
    /// waiting until the provider's hook timeout.
    @Test func routeConflictReleasesTheDuplicateBlockingConnection() async throws {
        let harness = await makeHarness()
        await seedCodexSession(in: harness.coordinator, policy: nil)

        let first = HookTransportConnectionID()
        harness.probe.emit(codexPermissionFrame(), on: first)
        _ = try await pollSnapshot(of: harness.coordinator) {
            self.pendingApproval(in: $0)?.responseCapability == .writeBack
        }
        #expect(await harness.probe.closed.isEmpty)

        let duplicate = HookTransportConnectionID()
        harness.probe.emit(codexPermissionFrame(), on: duplicate)
        try await waitUntil { await harness.probe.closed == [duplicate] }
        #expect(await harness.probe.closed == [duplicate])

        // The route still belongs to the first connection: submitting reaches the transport once.
        let snapshot = await harness.coordinator.latestSnapshot()
        let approval = try #require(pendingApproval(in: snapshot))
        try await harness.coordinator.submit(
            ApprovalSubmission(request: approval, decision: .approve)
        )
        #expect(await harness.probe.responses.count == 1)
        #expect(await harness.probe.closed.contains(duplicate))
        #expect(harness.yieldEvents.all.isEmpty)
    }

    @Test func yieldedApprovalNeverCreatesCardAtTurnCompletion() async throws {
        // A yielded card must not become a ghost card: after codex's own flow decides, the rollout turn terminal state closes the loop as usual.
        let harness = await makeHarness()
        await seedCodexSession(
            in: harness.coordinator,
            policy: .approvalPolicy(
                .autoAll,
                raw: RawApprovalPolicy(approvalPolicy: "never", sandboxPolicy: "danger-full-access"),
                reviewer: .unknown
            )
        )

        let connection = HookTransportConnectionID()
        harness.probe.emit(codexPermissionFrame(), on: connection)
        try await waitUntil { await harness.probe.closed == [connection] }

        await harness.coordinator.ingest([
            AgentObservation(
                sessionID: sessionID,
                occurredAt: baseTime.addingTimeInterval(50),
                observedAt: baseTime.addingTimeInterval(50),
                evidence: .persistedRecord,
                payload: .turn(
                    turnKey: "turn-1",
                    parentTurnKey: nil,
                    observation: .completed(TurnCompletionObservation(text: "done"))
                )
            )
        ])

        #expect(userInput(in: await harness.coordinator.latestSnapshot(), sessionID: sessionID) == nil)
    }

    /// GUI ownership yielding is independent of the reviewer (the human is in the GUI, the approval card comes from the native IPC side lane);
    /// in the pre-registration race window (presence has no owner) it yields to GUI on the safe side; the frame environment (terminal fields /
    /// bundle id) takes no part in the decision — in this window, approval for a CLI session falls back to codex's own terminal prompt
    /// (an accepted cost).
    enum NonCLIYieldRow: Sendable, CaseIterable {
        case guiHumanReviewer
        case guiAutoReviewReviewer
        case guiUnknownReviewer
        case unknownSurface

        var policy: SessionObservation {
            switch self {
            case .guiHumanReviewer:
                return .approvalPolicy(.autoWithExceptions, raw: nil, reviewer: .user)
            case .guiAutoReviewReviewer:
                return .approvalPolicy(.autoWithExceptions, raw: nil, reviewer: .autoReview)
            case .guiUnknownReviewer:
                return .approvalPolicy(.autoWithExceptions, raw: nil, reviewer: .unknown)
            case .unknownSurface:
                return .approvalPolicy(.askAlways, raw: nil, reviewer: .user)
            }
        }

        var surface: SessionSurface {
            if case .unknownSurface = self { return .unknown }
            return .gui
        }
    }

    @Test(arguments: NonCLIYieldRow.allCases)
    func nonCliSurfaceSessionYieldsWithoutCard(row: NonCLIYieldRow) async throws {
        let harness = await makeHarness()
        await seedCodexSession(
            in: harness.coordinator,
            policy: row.policy,
            surface: row.surface
        )
        let connection = HookTransportConnectionID()
        harness.probe.emit(codexPermissionFrame(), on: connection)
        try await waitUntil { await harness.probe.closed == [connection] }
        #expect(pendingApproval(in: await harness.coordinator.latestSnapshot()) == nil)
        #expect(await harness.probe.responses.isEmpty)
        try await waitUntil { harness.yieldEvents.all.count == 1 }
        #expect(harness.yieldEvents.all.first?.surface == row.surface)
    }

    @Test func switchingToAutoReleasesPendingHookAndBackToManualOnlyAffectsNewRequests() async throws {
        let harness = await makeHarness()
        await seedCodexSession(in: harness.coordinator, policy: nil)
        let first = HookTransportConnectionID()
        harness.probe.emit(codexPermissionFrame(), on: first)
        _ = try await pollSnapshot(of: harness.coordinator) { pendingApproval(in: $0) != nil }
        await harness.coordinator.ingest([AgentObservation(
            sessionID: sessionID, occurredAt: baseTime.addingTimeInterval(20), observedAt: baseTime.addingTimeInterval(20),
            evidence: .persistedRecord,
            payload: .session(.approvalPolicy(.autoWithExceptions, raw: nil, reviewer: .autoReview)),
            orderingStream: .approvalPolicy
        )])
        try await waitUntil { await harness.probe.closed == [first] }
        _ = try await pollSnapshot(of: harness.coordinator) { pendingApproval(in: $0) == nil }
        #expect(await harness.probe.responses.isEmpty)
        await harness.coordinator.ingest([AgentObservation(
            sessionID: sessionID, occurredAt: baseTime.addingTimeInterval(30), observedAt: baseTime.addingTimeInterval(30),
            evidence: .persistedRecord,
            payload: .session(.approvalPolicy(.autoWithExceptions, raw: nil, reviewer: .user)),
            orderingStream: .approvalPolicy
        )])
        let second = HookTransportConnectionID()
        harness.probe.emit(codexPermissionFrame(frameID: "new-manual"), on: second)
        let snapshot = try await pollSnapshot(of: harness.coordinator) { pendingApproval(in: $0)?.id.requestKey == "unbound:new-manual" }
        #expect(pendingApproval(in: snapshot)?.responseCapability == .writeBack)
        #expect(await harness.probe.closed == [first])
    }

    @Test func submissionAlreadyInFlightWinsOverModeChangeAndDuplicateClick() async throws {
        let probe = HookTransportProbe()
        await probe.holdResponses()
        let runtime = AgentWritebackCoordinator(transport: probe, codexIpc: CodexIPCReplyPortSpy())
        let id = UserInputID(turnID: TurnID(sessionID: sessionID, turnKey: "turn-1"), kind: .approval, requestKey: "tool")
        let request = ApprovalRequest(id: id, requestedAt: baseTime, toolActivityKey: "tool", responseCapability: .writeBack, prompt: ApprovalPrompt(operation: .shell(command: "echo hi")))
        let submission = try ApprovalSubmission(request: request, decision: .approve)
        let connection = HookTransportConnectionID()
        #expect(await runtime.registerBatch([id], on: connection))
        let send = Task { try await runtime.submit(submission) }
        try await waitUntil { await probe.responses.count == 1 }
        #expect(await runtime.yieldHookApprovals(sessionID: sessionID).isEmpty)
        await #expect(throws: UserInputWritebackError.routeUnavailable) { try await runtime.submit(submission) }
        #expect(await probe.closed.isEmpty)
        await probe.releaseResponse()
        try await send.value
        #expect(await runtime.yieldHookApprovals(sessionID: sessionID).isEmpty)
        await runtime.drain(requestIDs: [id])
        #expect(await probe.closed == [connection])
        #expect(await probe.responses.count == 1)
    }

    // MARK: - Harness

    private struct Harness {
        let coordinator: AgentMonitorCoordinator
        let probe: HookTransportProbe
        let yieldEvents: HookLaneYieldEventBox
    }

    private func makeHarness() async -> Harness {
        let probe = HookTransportProbe()
        let runtime = AgentWritebackCoordinator(
            transport: probe,
            codexIpc: CodexIPCReplyPortSpy()
        )
        let coordinator = AgentMonitorCoordinator(
            drainPort: runtime,
            completionPort: CompletionJumpPortSpy(),
            writebackPort: runtime,
            jumpPort: CompletionJumpPortSpy()
        )
        let ingress = AgentMonitorBridgeIngress(
            routeRuntime: runtime,
            lanes: [
                .codex: HookLaneConfiguration(
                    adapter: CodexObservationAdapter.self,
                    policy: HookLanePolicy(approvalYield: [
                        .gui: .always, .unknown: .always, .cli: .autoDecidedOnly
                    ]),
                    pairingMechanisms: [.toolPermission]
                ),
                .claudeCode: HookLaneConfiguration(
                    adapter: ClaudeObservationAdapter.self,
                    pairingMechanisms: [.toolPermission]
                ),
            ]
        )
        await ingress.attach(coordinator)
        await ingress.attach(probe)

        let yieldEvents = HookLaneYieldEventBox()
        let collector = Task { [ingress] in
            let stream = await ingress.yieldEvents
            for await event in stream {
                yieldEvents.append(event)
            }
        }
        _ = collector

        return Harness(coordinator: coordinator, probe: probe, yieldEvents: yieldEvents)
    }

    /// Session seed isomorphic to rollout lane products: started + turn + policy snapshot + attribution + alive.
    /// `policy` nil means no policy is cast (tier unknown); `surface` defaults to `.cli` (the terminal-bound
    /// session baseline, the hook card stays as before), `.unknown` means no attribution is cast (pre-registration race window).
    private func seedCodexSession(
        in coordinator: AgentMonitorCoordinator,
        policy: SessionObservation?,
        surface: SessionSurface = .cli
    ) async {
        var observations = [
            AgentObservation(
                sessionID: sessionID, occurredAt: baseTime, observedAt: baseTime,
                evidence: .persistedRecord, payload: .session(.started)
            ),
            AgentObservation(
                sessionID: sessionID,
                occurredAt: baseTime.addingTimeInterval(1),
                observedAt: baseTime.addingTimeInterval(1),
                evidence: .persistedRecord,
                payload: .turn(
                    turnKey: "turn-1", parentTurnKey: nil,
                    observation: .started(TurnStartObservation())
                )
            ),
        ]
        if let policy {
            observations.append(
                AgentObservation(
                    sessionID: sessionID,
                    occurredAt: baseTime.addingTimeInterval(2),
                    observedAt: baseTime.addingTimeInterval(2),
                    evidence: .persistedRecord,
                    payload: .session(policy),
                    orderingStream: .approvalPolicy
                )
            )
        }
        if surface != .unknown {
            observations.append(
                AgentObservation(
                    sessionID: sessionID,
                    occurredAt: baseTime.addingTimeInterval(2.5),
                    observedAt: baseTime.addingTimeInterval(2.5),
                    evidence: .persistedRecord,
                    payload: .session(.surface(surface))
                )
            )
        }
        await coordinator.ingest(observations)
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: sessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
            checkedAt: baseTime.addingTimeInterval(3)
        )])
    }

    /// claude session seed + bypassPermissions policy (presence goes first, autoDecided).
    private func seedClaudeSession(in coordinator: AgentMonitorCoordinator) async {
        await coordinator.ingest([
            AgentObservation(
                sessionID: claudeSessionID, occurredAt: baseTime, observedAt: baseTime,
                evidence: .directEvent, payload: .session(.started)
            ),
            AgentObservation(
                sessionID: claudeSessionID,
                occurredAt: baseTime.addingTimeInterval(1),
                observedAt: baseTime.addingTimeInterval(1),
                evidence: .directEvent,
                payload: .session(.approvalPolicy(
                    .autoAll,
                    raw: RawApprovalPolicy(approvalPolicy: "bypassPermissions", sandboxPolicy: nil),
                    reviewer: .unknown
                ))
            ),
            AgentObservation(
                sessionID: claudeSessionID,
                occurredAt: baseTime.addingTimeInterval(2),
                observedAt: baseTime.addingTimeInterval(2),
                evidence: .directEvent,
                payload: .turn(
                    turnKey: "turn-1", parentTurnKey: nil,
                    observation: .started(TurnStartObservation())
                )
            ),
        ])
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: claudeSessionID, liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
            checkedAt: baseTime.addingTimeInterval(3)
        )])
    }

    // MARK: - Frame builders

    private func codexPermissionFrame(
        frameID: String = "codex-perm-1",
        deliveryMode: DeliveryMode = .blocking,
        desktop: Bool = false
    ) -> HookIngestFrame {
        let payload = """
        {
          "hook_event_name": "PermissionRequest",
          "session_id": "conv-1",
          "transcript_path": "/tmp/rollout-conv-1.jsonl",
          "turn_id": "turn-1",
          "tool_name": "Bash",
          "tool_input": {"command": "echo hi", "description": "run echo"}
        }
        """
        return HookIngestFrame(
            provider: .codex,
            frameID: frameID,
            payload: Data(payload.utf8),
            context: desktop ? HookInvocationContext(
                bundleIdentifier: "com.openai.codex", capturedAt: baseTime.addingTimeInterval(10),
                cwd: "/tmp", parentPid: nil, termProgram: nil, termSessionId: nil, tmuxPane: nil, tty: nil
            ) : context(at: baseTime.addingTimeInterval(10)),
            deliveryMode: deliveryMode,
            observedAt: baseTime.addingTimeInterval(10)
        )
    }

    private func claudePermissionFrame() -> HookIngestFrame {
        let payload = """
        {
          "hook_event_name": "PermissionRequest",
          "session_id": "claude-1",
          "transcript_path": "/tmp/claude-1.jsonl",
          "prompt_id": "turn-1",
          "permission_mode": "bypassPermissions",
          "tool_name": "Bash",
          "tool_input": {"command": "echo claude", "description": "run echo"}
        }
        """
        return HookIngestFrame(
            provider: .claudeCode,
            frameID: "claude-perm-1",
            payload: Data(payload.utf8),
            context: context(at: baseTime.addingTimeInterval(10)),
            deliveryMode: .blocking,
            observedAt: baseTime.addingTimeInterval(10)
        )
    }

    private func context(at capturedAt: Date) -> HookInvocationContext {
        HookInvocationContext(
            bundleIdentifier: nil,
            capturedAt: capturedAt,
            cwd: "/tmp",
            parentPid: nil,
            termProgram: nil,
            termSessionId: nil,
            tmuxPane: nil,
            tty: nil
        )
    }

    // MARK: - Snapshot walking

    private func pendingApproval(
        in snapshot: AgentMonitorSnapshot?,
        sessionID: SessionID? = nil
    ) -> ApprovalRequest? {
        if case .approval(let request)? = pendingUserInput(in: snapshot, sessionID: sessionID ?? self.sessionID)?.request {
            return request
        }
        return nil
    }

    private func userInput(
        in snapshot: AgentMonitorSnapshot?,
        sessionID: SessionID
    ) -> UserInputActivity? {
        guard let presence = snapshot?.presences[sessionID] else { return nil }
        for (_, turn) in presence.turns {
            for activity in turn.activityLog.activities {
                guard case .userInput(let input) = activity else { continue }
                return input
            }
        }
        return nil
    }

    private func pendingUserInput(
        in snapshot: AgentMonitorSnapshot?,
        sessionID: SessionID
    ) -> UserInputActivity? {
        guard let presence = snapshot?.presences[sessionID] else { return nil }
        for (_, turn) in presence.turns {
            for activity in turn.activityLog.activities {
                guard case .userInput(let input) = activity, input.isPending else { continue }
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
