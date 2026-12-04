import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain

/// MCP elicitation (codex-contracts.md "MCP elicitation") Domain modeling regression tests.
///
/// Core invariants:
/// - kind × capability closure: userAction is always ∈ {dismissOnly, sourceOnly},
///   approval is always ∈ {writeBack, sourceOnly} (smoke tests construct the legal cells; illegal cells are guaranteed by the init
///   precondition and are not triggered as crashes in tests);
/// - capability partial order writeBack > dismissOnly > sourceOnly: sourceOnly must not
///   shadow a later dismissOnly observation of the same request (design/reduction.md "Requests");
/// - persist tier: merge takes the union, a submission must hit availablePersistence, deny is always nil;
/// - dismissal: only dismissOnly can be submitted, the default action is derived from destination;
/// - resolution: ordering semantics of `.userActionDismissed` and `.resolvedAtSource`;
/// - inbox projection and PresenceStatus ordering (plan → approval → userAction → question).
@Suite struct MCPElicitationModelingTests {

    private let sessionID = SessionID(product: .codex, productSessionID: "mcp-elicitation-session")
    private let turnKey = "mcp-elicitation-turn"
    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    private var turnID: TurnID {
        TurnID(sessionID: sessionID, turnKey: turnKey)
    }

    // MARK: - construction helper

    private func approvalRequest(
        capability: UserInputResponseCapability = .writeBack,
        persistence: Set<ApprovalPersistence> = [],
        requestedAt: Date = Date(timeIntervalSince1970: 1_783_000_000)
    ) -> ApprovalRequest {
        ApprovalRequest(
            id: UserInputID(turnID: turnID, kind: .approval, requestKey: "call_mcp_1"),
            requestedAt: requestedAt,
            toolActivityKey: "call_mcp_1",
            responseCapability: capability,
            prompt: ApprovalPrompt(
                operation: .mcpTool(server: "demo-server", tool: "ask_via_form", inputSummary: nil)
            ),
            availablePersistence: persistence
        )
    }

    private func userActionRequest(
        capability: UserInputResponseCapability,
        requestKey: String = "12",
        requestedAt: Date = Date(timeIntervalSince1970: 1_783_000_000),
        prompt: UserActionPrompt? = nil
    ) -> UserActionRequest {
        UserActionRequest(
            id: UserInputID(turnID: turnID, kind: .userAction, requestKey: requestKey),
            requestedAt: requestedAt,
            server: "demo-server",
            responseCapability: capability,
            prompt: prompt ?? UserActionPrompt(
                message: "Fill in form",
                detail: "field_a, field_b",
                destination: .mainWindow
            )
        )
    }

    // MARK: - observation identity key

    @Test func userActionObservationAnchorKeyIsElicitationKey() {
        let wrapped = UserInputRequestObservation.userAction(
            UserActionRequestObservation(
                elicitationKey: "12",
                server: "demo-server",
                responseCapability: .dismissOnly,
                prompt: UserActionPrompt(message: "Fill in form", destination: .mainWindow)
            )
        )
        #expect(wrapped.kind == .userAction)
        #expect(wrapped.anchorKey == "12")
        #expect(wrapped.toolActivityKey.isEmpty)
    }

    // MARK: - persist tier (ApprovalSubmission validation)

    @Test func approvalMergeUnionsAvailablePersistence() {
        let onceOnly = UserInputActivity(request: .approval(approvalRequest(persistence: [])))
        let withSession = UserInputActivity(request: .approval(approvalRequest(persistence: [.session])))
        guard case .approval(let merged) = onceOnly.merging(withSession).request else {
            Issue.record("merged request kind changed")
            return
        }
        #expect(merged.availablePersistence == [.session])
    }

    // MARK: - dismiss write-back

    @Test func dismissalRequiresDismissOnlyCapability() throws {
        _ = try UserActionDismissal(request: userActionRequest(capability: .dismissOnly), action: .decline)
        _ = try UserActionDismissal(request: userActionRequest(capability: .dismissOnly), action: .cancel)
        #expect(throws: UserActionDismissal.ValidationError.dismissalUnavailable) {
            _ = try UserActionDismissal(request: userActionRequest(capability: .sourceOnly), action: .decline)
        }
    }

    // MARK: - capability partial order and fallback

    @Test func sourceOnlyDoesNotMaskDismissOnlyOnMerge() {
        let earlier = UserInputActivity(request: .userAction(userActionRequest(capability: .sourceOnly)))
        let later = UserInputActivity(request: .userAction(userActionRequest(capability: .dismissOnly)))
        guard case .userAction(let merged) = earlier.merging(later).request else {
            Issue.record("merged request kind changed")
            return
        }
        #expect(merged.responseCapability == .dismissOnly)
    }

    @Test func routeUnavailableDegradesDismissOnlyToSourceOnly() {
        var activity = UserInputActivity(request: .userAction(userActionRequest(capability: .dismissOnly)))
        #expect(activity.markResponseRouteUnavailable() == true)
        guard case .userAction(let degraded) = activity.request else {
            Issue.record("request kind changed")
            return
        }
        #expect(degraded.responseCapability == .sourceOnly)
        // Already sourceOnly: no change
        #expect(activity.markResponseRouteUnavailable() == false)
    }

    // MARK: - resolution semantics

    @Test func dismissedResolutionWinsOverLaterResolvedAtSource() {
        var activity = UserInputActivity(request: .userAction(userActionRequest(capability: .dismissOnly)))
        activity.resolve(.userActionDismissed(action: .decline, at: baseTime))
        #expect(!activity.isPending)
        // Snapshot-disappeared recheck (resolvedAtSource) does not override an explicit dismiss result
        activity.resolve(.resolvedAtSource(at: baseTime.addingTimeInterval(1)))
        guard case .userActionDismissed(.decline, let at)? = activity.resolution else {
            Issue.record("resolution lost or changed: \(String(describing: activity.resolution))")
            return
        }
        #expect(at == baseTime)
    }

    // MARK: - inbox projection and PresenceStatus ordering

    @Test func inboxProjectsPendingUserActionsInFirstSeenOrder() {
        let inbox = UserInputInbox(requests: [
            .userAction(userActionRequest(capability: .sourceOnly, requestKey: "12")),
            .approval(approvalRequest(capability: .sourceOnly)),
            .userAction(userActionRequest(capability: .dismissOnly, requestKey: "13")),
        ])
        #expect(inbox.pendingUserActions.map(\.id.requestKey) == ["12", "13"])
    }

    @Test func approvalSubmissionPersistenceValidation() throws {
        // Allow once: nil is always legal (both approve / deny work)
        _ = try ApprovalSubmission(request: approvalRequest(persistence: [.session]), decision: .approve)
        _ = try ApprovalSubmission(request: approvalRequest(persistence: [.session]), decision: .deny)
        // A declared session tier can be submitted
        _ = try ApprovalSubmission(
            request: approvalRequest(persistence: [.session]),
            decision: .approve,
            persistence: .session
        )
        // An undeclared tier cannot be submitted
        #expect(throws: ApprovalSubmission.ValidationError.persistenceUnavailable) {
            _ = try ApprovalSubmission(
                request: approvalRequest(persistence: []),
                decision: .approve,
                persistence: .session
            )
        }
        // deny does not carry a tier
        #expect(throws: ApprovalSubmission.ValidationError.persistenceUnavailable) {
            _ = try ApprovalSubmission(
                request: approvalRequest(persistence: [.session]),
                decision: .deny,
                persistence: .session
            )
        }
        // sourceOnly has no write-back channel
        #expect(throws: ApprovalSubmission.ValidationError.writeBackUnavailable) {
            _ = try ApprovalSubmission(
                request: approvalRequest(capability: .sourceOnly, persistence: [.session]),
                decision: .approve
            )
        }
    }
}
