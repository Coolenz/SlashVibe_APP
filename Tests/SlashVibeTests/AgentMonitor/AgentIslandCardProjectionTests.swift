import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
@testable import SlashVibeApp
import SlashVibeDomain
import Testing

/// AgentIslandModel projection: presence title / workingDirectory / jumpAnchor / duration
/// mapped to the display fields of IslandCard.
@Suite @MainActor struct AgentIslandCardProjectionTests {

    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    @Test
    func accountQuotaAttachesToProviderCardsFromQuotaMap() async throws {
        // Card header quota row: the quota map is looked up by agentId and injected into the provider-matching
        // card; value semantics = remaining balance (100 − used), same convention as the hardware token widget.
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let coordinator = env.coordinator
        let quotaCoordinator = AgentQuotaCoordinator(sources: [])
        let claudeSession = SessionID(product: .claudeCode, productSessionID: "session-quota-claude")
        await ingestAndAdmit(coordinator, [
            observation(claudeSession, at: baseTime, .session(.started)),
            observation(claudeSession, at: baseTime.addingTimeInterval(5), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "do something")))),
        ])
        await quotaCoordinator.ingest(AgentQuotaSnapshot(
            agentId: AgentQuotaCoordinator.claudeCodeAgentID,
            observedAt: baseTime,
            primary: AgentQuotaWindow(
                usedPercent: 30, windowMinutes: 300,
                resetsAt: baseTime.addingTimeInterval(4_800)),
            secondary: AgentQuotaWindow(usedPercent: 55, windowMinutes: 10_080)))

        let model = env.makeModel(quota: quotaCoordinator)
        model.activate()

        let card = try await waitForQuotaAttached(model, sessionID: claudeSession)

        let quota = try #require(card.accountQuota)
        #expect(quota.primaryRemainingPercent == 70)
        #expect(quota.primaryWindowMinutes == 300)
        #expect(quota.secondaryRemainingPercent == 45)
        #expect(quota.secondaryWindowMinutes == 10_080)
        #expect(quota.primaryResetsAt == baseTime.addingTimeInterval(4_800))
    }

    @Test
    func abortedCardProjectsAsIdle() async throws {
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let coordinator = env.coordinator
        let sessionID = SessionID(product: .codex, productSessionID: "session-aborted")
        await ingestAndAdmit(coordinator, [
            observation(sessionID, at: baseTime, .session(.started)),
            observation(sessionID, at: baseTime.addingTimeInterval(5), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "do something")))),
            observation(sessionID, at: baseTime.addingTimeInterval(65), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .aborted(TurnCompletionObservation()))),
        ])

        let model = env.makeModel()
        model.activate()
        let card = try await waitForCard(model, sessionID: sessionID)

        // Domain state keeps .aborted, the UI presents it as IDLE.
        #expect(card.status == .aborted)
        #expect(card.body == .ready)
        #expect(card.status.islandBadgeTitle == AppCopy.islandStatusIdle)
        #expect(card.workStartedAt == nil)
        #expect(card.turnProgressText == nil)
    }

    @Test
    func cardsSortByUserPromptRecencyNotAgentActivity() async throws {
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let coordinator = env.coordinator
        let aborted = SessionID(product: .codex, productSessionID: "session-aborted-recency")
        let completed = SessionID(product: .codex, productSessionID: "session-completed-recency")
        await ingestAndAdmit(coordinator, [
            // aborted: prompt early (+5), agent activity late (+130 aborted).
            observation(aborted, at: baseTime, .session(.started)),
            observation(aborted, at: baseTime.addingTimeInterval(5), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "do something")))),
            observation(aborted, at: baseTime.addingTimeInterval(130), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .aborted(TurnCompletionObservation()))),
            // completed: prompt late (+40), agent activity early (+60 completed).
            observation(completed, at: baseTime, .session(.started)),
            observation(completed, at: baseTime.addingTimeInterval(40), .turn(
                turnKey: "turn-b", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "do something")))),
            observation(completed, at: baseTime.addingTimeInterval(60), .turn(
                turnKey: "turn-b", parentTurnKey: nil,
                observation: .completed(TurnCompletionObservation(text: "done")))),
        ])

        let model = env.makeModel()
        model.activate()
        _ = try await waitForCard(model, sessionID: aborted)
        _ = try await waitForCard(model, sessionID: completed)

        // Sort key = time the user's most recent prompt was sent (main turn startedAt): the completed one's prompt
        // is newer, so it sorts first even though its agent activity (+60) is earlier than aborted (+130).
        let order = model.uiState.cards.map(\.sessionID)
        #expect(order.firstIndex(of: completed)! < order.firstIndex(of: aborted)!)
    }

    @Test
    func parallelApprovalsShareOneSessionCard() async throws {
        // Two parallel approvals in the same session (Codex parallel escalated tools): each session may have only one card,
        // both approvals are collected in this card (earlier sourceOnly + later writeBack coexist),
        // approve all is session-level (counts only the session's writeback-capable approvals).
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let coordinator = env.coordinator
        let sessionID = SessionID(product: .codex, productSessionID: "session-parallel-approvals")
        await ingestAndAdmit(coordinator, [
            observation(sessionID, at: baseTime, .session(.started)),
            observation(sessionID, at: baseTime.addingTimeInterval(5), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "do something")))),
            approvalObservation(
                sessionID, turnKey: "turn-a", at: baseTime.addingTimeInterval(10),
                key: "call_A", command: "git clone repo-A", capability: .sourceOnly),
            approvalObservation(
                sessionID, turnKey: "turn-a", at: baseTime.addingTimeInterval(11),
                key: "call_B", command: "git clone repo-B", capability: .writeBack),
        ])

        let model = env.makeModel()
        model.activate()
        let card = try await waitForCard(model, sessionID: sessionID)

        // One card carries all approvals, identity = session.
        let cards = model.uiState.cards.filter { $0.sessionID == sessionID }
        #expect(cards.count == 1)
        #expect(card.id == .session(sessionID))

        guard case .approval(let body) = card.body else {
            Issue.record("expected approval card body, got \(card.body)")
            return
        }
        // Ordered by request arrival: call_A (sourceOnly) first, call_B (writeBack) after.
        #expect(body.items.count == 2)
        #expect(body.items[0].request.toolActivityKey == "call_A")
        #expect(!body.items[0].canWriteBack)
        #expect(body.items[1].request.toolActivityKey == "call_B")
        #expect(body.items[1].canWriteBack)
        // Session-level approve all counts only writeback-capable items.
        #expect(body.approveAllCount == 1)
        // No matching tool (this test sends only approvals, no PreToolUse) → both approvals become independent rows,
        // and the merged row list follows approval arrival order.
        #expect(card.tools.count == 2)
        #expect(card.tools[0].id == "call_A")
        #expect(card.tools[0].pendingApproval?.canWriteBack == false)
        #expect(card.tools[1].id == "call_B")
        #expect(card.tools[1].pendingApproval?.canWriteBack == true)
    }

    @Test
    func approvalMergesIntoMatchingRunningToolRow() async throws {
        // PreToolUse + PermissionRequest (requestKey = activityKey) → the domain binds
        // ToolActivity.approvalRequestID; the projection merges the approval into the matching tool row (decision row),
        // and other running tools stay plain rows.
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let coordinator = env.coordinator
        let sessionID = SessionID(product: .codex, productSessionID: "session-paired-approval")
        await ingestAndAdmit(coordinator, [
            observation(sessionID, at: baseTime, .session(.started)),
            observation(sessionID, at: baseTime.addingTimeInterval(5), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "do something")))),
            toolObservation(
                sessionID, turnKey: "turn-a", at: baseTime.addingTimeInterval(10),
                key: "call_1", command: "git clone repo-A"),
            approvalObservation(
                sessionID, turnKey: "turn-a", at: baseTime.addingTimeInterval(11),
                key: "call_1", command: "git clone repo-A", capability: .writeBack),
            toolObservation(
                sessionID, turnKey: "turn-a", at: baseTime.addingTimeInterval(12),
                key: "call_2", command: "xcodebuild build"),
        ])

        let model = env.makeModel()
        model.activate()
        let card = try await waitForCard(model, sessionID: sessionID)

        guard case .approval(let body) = card.body else {
            Issue.record("expected approval card body, got \(card.body)")
            return
        }
        #expect(body.approveAllCount == 1)

        // Merged rows: call_1 is a decision row (approval merged into the tool row), call_2 is a plain running row (no approval).
        #expect(card.tools.count == 2)
        #expect(card.tools[0].id == "call_1")
        #expect(card.tools[0].name == "shell")
        #expect(card.tools[0].summary == "git clone repo-A")
        #expect(card.tools[0].pendingApproval?.request.id.requestKey == "call_1")
        #expect(card.tools[0].pendingApproval?.canWriteBack == true)
        #expect(card.tools[1].id == "call_2")
        #expect(card.tools[1].summary == "xcodebuild build")
        #expect(card.tools[1].pendingApproval == nil)
    }

    @Test
    func approvalCardFallsBackToSourceOnlyWhenNothingIsWriteBack() async throws {
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let coordinator = env.coordinator
        let sessionID = SessionID(product: .codex, productSessionID: "session-source-only")
        await ingestAndAdmit(coordinator, [
            observation(sessionID, at: baseTime, .session(.started)),
            observation(sessionID, at: baseTime.addingTimeInterval(5), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "do something")))),
            approvalObservation(
                sessionID, turnKey: "turn-a", at: baseTime.addingTimeInterval(10),
                key: "call_A", command: "git clone repo-A", capability: .sourceOnly),
        ])

        let model = env.makeModel()
        model.activate()
        let card = try await waitForCard(model, sessionID: sessionID)

        guard case .approval(let body) = card.body else {
            Issue.record("expected approval card body, got \(card.body)")
            return
        }
        #expect(body.items.count == 1)
        #expect(!body.items[0].canWriteBack)
        #expect(body.items[0].request.toolActivityKey == "call_A")
    }

    // MARK: - Plan approval projection

    struct PlanApprovalProjectionRow: CustomTestStringConvertible, Sendable {
        let name: String
        let product: AgentProduct
        let sessionKey: String
        let assistantAnchored: Bool
        let writeBack: Bool
        let expectedOptionKeys: [String]

        var testDescription: String { name }
    }

    @Test(arguments: [
        PlanApprovalProjectionRow(
            name: "write-back card projects response options",
            product: .claudeCode,
            sessionKey: "session-plan-writeback",
            assistantAnchored: false,
            writeBack: true,
            expectedOptionKeys: ["auto", "manual", "revise", "reject"]),
        PlanApprovalProjectionRow(
            name: "source-only card projects no write-back",
            product: .codex,
            sessionKey: "session-plan-source-only",
            assistantAnchored: true,
            writeBack: false,
            expectedOptionKeys: []),
    ])
    func planApprovalCardProjectsOptionsAndWriteBack(row: PlanApprovalProjectionRow) async throws {
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let coordinator = env.coordinator
        let sessionID = SessionID(product: row.product, productSessionID: row.sessionKey)
        let options: [PlanApprovalResponseOption] = row.writeBack ? [
            .init(key: "auto", title: "Auto mode"),
            .init(key: "manual", title: "Manual approval"),
            .init(key: "revise", title: "Tell Claude what to change", allowsFeedback: true),
            .init(key: "reject", title: "Reject"),
        ] : []
        await ingestAndAdmit(coordinator, [
            observation(sessionID, at: baseTime, .session(.started)),
            observation(sessionID, at: baseTime.addingTimeInterval(5), .turn(
                turnKey: "turn-a", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "plan a task")))),
            planApprovalObservation(
                sessionID, turnKey: "turn-a", at: baseTime.addingTimeInterval(10),
                anchor: row.assistantAnchored
                    ? .assistantMessage(key: "msg_01")
                    : .toolActivity(key: "toolu_01", toolName: "ExitPlanMode"),
                capability: row.writeBack ? .writeBack : .sourceOnly,
                options: options,
                plan: "# plan\n1. step"),
        ])

        let model = env.makeModel()
        model.activate()
        let card = try await waitForCard(model, sessionID: sessionID)

        guard case .planApproval(let body) = card.body else {
            Issue.record("expected planApproval card body, got \(card.body)")
            return
        }
        #expect(body.items.count == 1)
        #expect(body.items[0].canWriteBack == row.writeBack)
        #expect(body.items[0].request.responseOptions.map(\.key) == row.expectedOptionKeys)
    }

    // MARK: - Helpers

    private func observation(
        _ sessionID: SessionID, at date: Date, _ payload: AgentObservationPayload
    ) -> AgentObservation {
        // direct evidence (hook live event shape): this suite tests projection mapping, unrelated to admission semantics;
        // persisted discovery builds discovered candidates, which are not projected into the snapshot (see T12DomainAdmissionTests).
        AgentObservation(
            sessionID: sessionID, occurredAt: date, observedAt: date,
            evidence: .directEvent, payload: payload)
    }

    private func approvalObservation(
        _ sessionID: SessionID,
        turnKey: String,
        at date: Date,
        key: String,
        command: String,
        capability: UserInputResponseCapability
    ) -> AgentObservation {
        let request = UserInputRequestObservation.approval(
            ApprovalRequestObservation(
                toolActivityKey: key,
                responseCapability: capability,
                prompt: ApprovalPrompt(operation: .shell(command: command))
            )
        )
        return AgentObservation(
            sessionID: sessionID, occurredAt: date, observedAt: date,
            evidence: .persistedRecord,
            payload: .activity(
                turnKey: turnKey,
                observation: .userInput(UserInputActivityObservation(
                    requestKey: key, kind: .approval,
                    update: .requested(request)
                ))
            )
        )
    }

    private func planApprovalObservation(
        _ sessionID: SessionID,
        turnKey: String,
        at date: Date,
        anchor: PlanApprovalAnchor,
        capability: UserInputResponseCapability,
        options: [PlanApprovalResponseOption],
        plan: String
    ) -> AgentObservation {
        let request = UserInputRequestObservation.planApproval(
            PlanApprovalRequestObservation(
                anchor: anchor,
                responseCapability: capability,
                responseOptions: options,
                prompt: PlanApprovalPrompt(plan: plan)
            )
        )
        return AgentObservation(
            sessionID: sessionID, occurredAt: date, observedAt: date,
            evidence: .persistedRecord,
            payload: .activity(
                turnKey: turnKey,
                observation: .userInput(UserInputActivityObservation(
                    requestKey: anchor.key, kind: .planApproval,
                    update: .requested(request)
                ))
            )
        )
    }

    private func toolObservation(
        _ sessionID: SessionID,
        turnKey: String,
        at date: Date,
        key: String,
        command: String
    ) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID, occurredAt: date, observedAt: date,
            evidence: .persistedRecord,
            payload: .activity(
                turnKey: turnKey,
                observation: .tool(ToolActivityObservation(
                    activityKey: key,
                    update: .started(operation: .shell(command: command))
                ))
            )
        )
    }

    /// direct events are distinguished by type (design/perception.md "Bookkeeping"): SessionStart direct (.session) only builds a candidate,
    /// which must be probed .alive to become present before being projected into the snapshot; non-SessionStart direct
    /// (.turn/.activity) becomes present directly. The observation helper of this suite uses
    /// .session(.started) to build a candidate, then promoteAlive feeds .alive → the IslandCard becomes visible.
    private func promoteAlive(
        _ coordinator: AgentMonitorCoordinator,
        _ sessionID: SessionID,
        at time: Date
    ) async {
        await coordinator.ingest([SessionLivenessEvent(
            sessionID: sessionID,
            liveness: .alive(AgentProcessIdentity(pid: 7001, launchTime: nil, kind: .guiApp), reliability: .authoritative),
            checkedAt: time.addingTimeInterval(1))])
    }

    /// Batch ingest + feed probe `.alive` so all involved sessions become present.
    /// The probe takes the latest instant across all observations -- the hold window decays relative to the probe clock,
    /// and the probe must not be earlier than the clock watermark, so the card does not flicker out of the snapshot.
    private func ingestAndAdmit(
        _ coordinator: AgentMonitorCoordinator,
        _ observations: [AgentObservation],
        at time: Date = Date(timeIntervalSince1970: 1_783_000_000)
    ) async {
        await coordinator.ingest(observations)
        let latest = observations.map(\.occurredAt).max() ?? time
        let sessionIDs = Set(observations.map(\.sessionID))
        for id in sessionIDs {
            await promoteAlive(coordinator, id, at: max(latest, time))
        }
    }

    private func waitForCard(
        _ model: AgentIslandModel, sessionID: SessionID
    ) async throws -> IslandCard {
        let cards = try await waitForCards(model, sessionID: sessionID, count: 1)
        return cards[0]
    }

    private func waitForCards(
        _ model: AgentIslandModel, sessionID: SessionID, count: Int
    ) async throws -> [IslandCard] {
        for _ in 0..<100 {
            let cards = model.uiState.cards.filter { $0.sessionID == sessionID }
            if cards.count >= count {
                return Array(cards.prefix(count))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw ProjectionTimeout()
    }

    /// Waits until a session's card carries accountQuota (the quota stream is an independent subscription, and arriving later than the
    /// presence snapshot is normal timing).
    private func waitForQuotaAttached(
        _ model: AgentIslandModel, sessionID: SessionID
    ) async throws -> IslandCard {
        for _ in 0..<100 {
            if let card = model.uiState.cards
                .first(where: { $0.sessionID == sessionID && $0.accountQuota != nil }) {
                return card
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw ProjectionTimeout()
    }

    private struct ProjectionTimeout: Error {}
}
