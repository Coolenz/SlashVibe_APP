import Foundation
import SlashVibeDomain
import SlashVibeApplication
import SlashVibeInfrastructure
import Testing

/// Regression tests for the unified `ApprovalMode` modeling: provider raw-value mapping + parsing of the two rollout policy snapshot paths
/// + review increments (reviewer truth table, claude per-event refresh, Guardian subthread filtering).
///
/// The schema anchors are taken from a real-device rollout (gpt-6-astra, approval_policy=never +
/// danger-full-access): the top-level `turn_context` line carries `sandbox_policy{type}`;
/// `thread_settings_applied` of `event_msg` carries nested `thread_settings` and
/// `active_permission_profile{id}`. codex iterates fast (0.153→0.154 in just 3 days),
/// and schema drift is caught here.
@Suite struct ApprovalModeModelingTests {

    private let session = CodexRolloutSessionMeta(
        threadID: "approval-mode-thread", cwd: "/tmp", transcriptPath: "/tmp/t.jsonl")
    private let observedAt = Date(timeIntervalSince1970: 1_783_000_000)

    // MARK: - codex approval_policy → ApprovalMode

    @Test(arguments: [
        ("untrusted", ApprovalMode.askAlways),
        ("on-request", ApprovalMode.autoWithExceptions),
        ("on-failure", ApprovalMode.autoWithExceptions),
        ("never", ApprovalMode.autoAll),
        ("yolo-but-unknown", ApprovalMode.unknown),
    ])
    func codexApprovalPolicyMapping(raw: String, expected: ApprovalMode) {
        #expect(CodexRolloutParser.codexApprovalMode(approvalPolicy: raw) == expected)
    }

    // MARK: - claude permission_mode → ApprovalMode

    @Test(arguments: [
        ("default", ApprovalMode.askAlways),
        ("acceptEdits", ApprovalMode.autoWithExceptions),
        ("bypassPermissions", ApprovalMode.autoAll),
        ("plan", ApprovalMode.unknown),
        ("auto", ApprovalMode.autoWithExceptions),
        ("dontAsk", ApprovalMode.unknown),
        ("custom-unknown", ApprovalMode.unknown),
    ])
    func claudePermissionModeMapping(raw: String, expected: ApprovalMode) {
        #expect(ClaudeObservationAdapter.approvalMode(permissionMode: raw) == expected)
    }

    // MARK: - codex approvals_reviewer → ApprovalsReviewer

    @Test(arguments: [
        ("user", ApprovalsReviewer.user),
        ("auto_review", ApprovalsReviewer.autoReview),
        ("", ApprovalsReviewer.unknown),
        ("weird-value", ApprovalsReviewer.unknown),
    ])
    func codexApprovalsReviewerMapping(raw: String, expected: ApprovalsReviewer) {
        #expect(CodexRolloutParser.codexApprovalsReviewer(raw) == expected)
    }

    // MARK: - approvalsAutoDecided truth table (business predicate of the hang axis)

    /// Both `never` (autoAll) and reviewer=auto_review mean escalation approval is decided by an automated flow,
    /// and a blocking hook card hangs on such sessions; other combinations are decided by a human or unknown.
    @Test(arguments: [
        (ApprovalMode.autoAll, ApprovalsReviewer.user, true),
        (ApprovalMode.autoAll, ApprovalsReviewer.autoReview, true),
        (ApprovalMode.autoAll, ApprovalsReviewer.unknown, true),
        (ApprovalMode.autoWithExceptions, ApprovalsReviewer.autoReview, true),
        (ApprovalMode.autoWithExceptions, ApprovalsReviewer.user, false),
        (ApprovalMode.autoWithExceptions, ApprovalsReviewer.unknown, false),
        (ApprovalMode.askAlways, ApprovalsReviewer.user, false),
        (ApprovalMode.unknown, ApprovalsReviewer.unknown, false),
    ])
    func approvalsAutoDecidedTruthTable(mode: ApprovalMode, reviewer: ApprovalsReviewer, expected: Bool) {
        let presence = AgentPresence(
            session: SessionDescriptor(id: SessionID(product: .codex, productSessionID: "truth-table")),
            approvalMode: mode,
            approvalsReviewer: reviewer
        )
        #expect(presence.approvalsAutoDecided == expected)
    }

    // MARK: - turn_context top-level line (real-device schema)

    /// turn_context top-level rows: policy / raw sandbox value / reviewer, three fields through the same parse entry.
    /// Two rows cover two shapes: no reviewer field (default .unknown) and explicit `approvals_reviewer`.
    @Test(arguments: ["legacy", "withReviewer"])
    func turnContextLineYieldsPolicyWithSandboxAndReviewer(scenario: String) throws {
        let line = scenario == "legacy"
            ? #"{"timestamp":"2026-09-09T12:55:00.000Z","type":"turn_context","payload":{"turn_id":"t-1","approval_policy":"never","sandbox_policy":{"type":"danger-full-access"}}}"#
            : #"{"timestamp":"2026-09-09T12:55:00.000Z","type":"turn_context","payload":{"turn_id":"t-1","approval_policy":"on-request","approvals_reviewer":"auto_review","sandbox_policy":{"type":"workspace-write"}}}"#
        let output = CodexRolloutParser.parse(
            line: line, session: session, observedAt: observedAt, currentTurnKey: "t-1")

        let observation = try #require(output.observations.first)
        guard case .session(.approvalPolicy(let mode, let raw, let reviewer)) = observation.payload else {
            Issue.record("expected approvalPolicy session observation, got \(observation.payload)")
            return
        }
        if scenario == "legacy" {
            #expect(mode == .autoAll)
            #expect(raw?.approvalPolicy == "never")
            #expect(raw?.sandboxPolicy == "danger-full-access")
            #expect(reviewer == .unknown)
        } else {
            #expect(mode == .autoWithExceptions)
            #expect(raw?.approvalPolicy == "on-request")
            #expect(raw?.sandboxPolicy == "workspace-write")
            #expect(reviewer == .autoReview)
        }
    }

    // MARK: - event_msg thread_settings_applied (real-device schema, sandbox via active_permission_profile)

    @Test func threadSettingsAppliedYieldsPolicyWithProfileDerivedSandbox() throws {
        let line = """
        {"timestamp":"2026-09-09T12:54:48.000Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"approval-mode-thread","thread_settings":{"model":"gpt-6-astra","approval_policy":"never","approvals_reviewer":"user","permission_profile":{"type":"disabled"},"active_permission_profile":{"id":":danger-full-access"}}}}
        """
        let output = CodexRolloutParser.parse(
            line: line, session: session, observedAt: observedAt, currentTurnKey: nil)

        let observation = try #require(output.observations.first)
        guard case .session(.approvalPolicy(let mode, let raw, let reviewer)) = observation.payload else {
            Issue.record("expected approvalPolicy session observation, got \(observation.payload)")
            return
        }
        #expect(mode == .autoAll)
        #expect(raw?.approvalPolicy == "never")
        #expect(raw?.sandboxPolicy == "danger-full-access")
        #expect(reviewer == .user)
    }

    // MARK: - Guardian subthread filtering

    /// `never` / `read-only` of a subthread (including a Guardian evaluation thread, `session_meta.thread_source == "subagent"`)
    /// is not the user session's level; neither policy line path may emit `.approvalPolicy`.
    @Test(arguments: [
        #"{"timestamp":"2026-09-09T12:55:00.000Z","type":"turn_context","payload":{"turn_id":"t-1","approval_policy":"never","sandbox_policy":{"type":"read-only"}}}"#,
        #"{"timestamp":"2026-09-09T12:54:48.000Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"approval_policy":"never","approvals_reviewer":"user","active_permission_profile":{"id":":read-only"}}}}"#,
    ])
    func subagentThreadEmitsNoApprovalPolicy(line: String) {
        let subagentSession = CodexRolloutSessionMeta(
            threadID: "guardian-thread", cwd: "/tmp", transcriptPath: "/tmp/t.jsonl",
            parentThreadID: "main-thread")
        let output = CodexRolloutParser.parse(
            line: line, session: subagentSession, observedAt: observedAt, currentTurnKey: nil)
        #expect(output.observations.isEmpty)
    }

    // MARK: - No policy / missing fields silently ignored

    @Test(arguments: [
        #"{"timestamp":"2026-09-09T12:55:00.000Z","type":"turn_context","payload":{"turn_id":"t-1"}}"#,
        #"{"timestamp":"2026-09-09T12:55:00.000Z","type":"turn_context","payload":{"approval_policy":""}}"#,
        #"{"timestamp":"2026-09-09T12:55:00.000Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6-astra"}}}"#,
    ])
    func missingPolicyFieldsProduceNoObservation(line: String) {
        let output = CodexRolloutParser.parse(
            line: line, session: session, observedAt: observedAt, currentTurnKey: nil)
        #expect(output.observations.isEmpty)
    }

    // MARK: - claude per-event refresh (permission_mode is a common field)

    private let claudeSessionID = "claude-approval-session"
    private let claudeTurnKey = "claude-approval-turn"
    private let claudeCapturedAt = Date(timeIntervalSince1970: 1_783_000_100)

    private func claudeContext() -> HookInvocationContext {
        let json = """
        {"bundle_identifier":"com.apple.Terminal","captured_at":"2026-01-01T00:00:00Z","cwd":"/tmp/fixture","parent_pid":4242,"term_program":"Apple_Terminal","term_session_id":"s1","tmux_pane":"","tty":""}
        """
        return try! JSONDecoder().decode(HookInvocationContext.self, from: Data(json.utf8))
    }

    private func adaptClaude(_ json: String, frameID: String) -> [AgentObservation] {
        let result = ClaudeObservationAdapter.observations(
            frameID: frameID,
            payload: Data(json.utf8),
            context: claudeContext(),
            deliveryMode: .fireAndForget,
            observedAt: claudeCapturedAt
        )
        switch result {
        case .success(let observations): return observations
        case .failure(let rejection):
            Issue.record("adapter rejected frame: \(rejection)")
            return []
        }
    }

    private func claudeApprovalPolicy(_ observations: [AgentObservation]) -> (ApprovalMode, ApprovalsReviewer)? {
        for observation in observations {
            guard case .session(.approvalPolicy(let mode, _, let reviewer)) = observation.payload else { continue }
            return (mode, reviewer)
        }
        return nil
    }

    /// Mid-session permission mode switch: every event carrying `permission_mode` appends a policy snapshot,
    /// SessionStart is just the first beat; claude has no reviewer concept, always `.unknown`.
    @Test(arguments: [
        ("SessionStart", "default", ApprovalMode.askAlways),
        ("UserPromptSubmit", "acceptEdits", ApprovalMode.autoWithExceptions),
        ("Stop", "bypassPermissions", ApprovalMode.autoAll),
        ("UserPromptSubmit", "auto", ApprovalMode.autoWithExceptions),
        ("UserPromptSubmit", "dontAsk", ApprovalMode.unknown),
    ])
    func claudeEveryEventCarryingPermissionModeRefreshesPolicy(
        hookEvent: String, permissionMode: String, expectedMode: ApprovalMode
    ) {
        var json = """
        {"hook_event_name":"\(hookEvent)","session_id":"\(claudeSessionID)","prompt_id":"\(claudeTurnKey)","permission_mode":"\(permissionMode)"}
        """
        if hookEvent == "SessionStart" {
            json = """
            {"hook_event_name":"SessionStart","session_id":"\(claudeSessionID)","permission_mode":"\(permissionMode)"}
            """
        }
        let observations = adaptClaude(json, frameID: "frame-\(hookEvent)")

        let policy = try! #require(claudeApprovalPolicy(observations))
        #expect(policy.0 == expectedMode)
        #expect(policy.1 == .unknown)
    }

    /// An event not carrying `permission_mode` emits no policy snapshot (stale window = until the next event that carries the field).
    @Test func claudeEventWithoutPermissionModeEmitsNoPolicy() {
        let json = """
        {"hook_event_name":"UserPromptSubmit","session_id":"\(claudeSessionID)","prompt_id":"\(claudeTurnKey)"}
        """
        let observations = adaptClaude(json, frameID: "frame-no-mode")
        #expect(claudeApprovalPolicy(observations) == nil)
    }

    // MARK: - reducer reduction (mergeApprovalPolicy)

    private let reducerSessionID = SessionID(product: .codex, productSessionID: "reducer-approval")
    private let reducerBaseTime = Date(timeIntervalSince1970: 1_783_000_200)

    /// A direct turn builds a candidate, probe .alive moves it to present.
    private func workingRegistry() -> AgentPresenceIndex {
        let start = AgentObservation(
            sessionID: reducerSessionID,
            occurredAt: reducerBaseTime,
            observedAt: reducerBaseTime,
            evidence: .directEvent,
            payload: .turn(
                turnKey: "turn-1", parentTurnKey: nil,
                observation: .started(TurnStartObservation(taskPrompt: "run task"))
            )
        )
        var result = AgentObservationReducer.reduce(start, in: AgentPresenceIndex()).registry
        result = LivenessReducer.reduce(
            SessionLivenessEvent(
                sessionID: reducerSessionID,
                liveness: .alive(
                    AgentProcessIdentity(
                        pid: 8001, launchTime: reducerBaseTime.addingTimeInterval(-100), kind: .guiApp),
                    reliability: .authoritative),
                checkedAt: reducerBaseTime.addingTimeInterval(1)
            ),
            in: result).registry
        return result
    }

    private func policyObservation(
        occurredAt: Date, mode: ApprovalMode, reviewer: ApprovalsReviewer,
        raw: RawApprovalPolicy? = nil
    ) -> AgentObservation {
        AgentObservation(
            sessionID: reducerSessionID,
            occurredAt: occurredAt,
            observedAt: occurredAt,
            evidence: .directEvent,
            payload: .session(.approvalPolicy(mode, raw: raw, reviewer: reviewer)),
            orderingStream: .approvalPolicy
        )
    }

    private func expectIgnored(
        _ disposition: AgentObservationDisposition,
        reason: AgentObservationIgnoreReason,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard case .ignored(let actual) = disposition else {
            Issue.record("expected ignored(\(reason)), got \(disposition)", sourceLocation: sourceLocation)
            return
        }
        #expect(actual == reason, sourceLocation: sourceLocation)
    }

    /// A policy snapshot is not liveness evidence (ignored when there is no session) + identical values are idempotent + a reviewer change resubmits
    /// + a late old snapshot does not roll back.
    @Test func mergeApprovalPolicyReduction() {
        // Session does not exist: no implicit session is built.
        let orphan = AgentObservationReducer.reduce(
            policyObservation(occurredAt: reducerBaseTime, mode: .autoAll, reviewer: .unknown),
            in: AgentPresenceIndex()
        )
        expectIgnored(orphan.disposition, reason: .stale)
        #expect(orphan.registry.allPresences[reducerSessionID] == nil)

        var registry = workingRegistry()
        #expect(registry.presentPresences[reducerSessionID] != nil)

        // Identical values are idempotent (unknown/unknown equals the initial default).
        let duplicate = AgentObservationReducer.reduce(
            policyObservation(occurredAt: reducerBaseTime.addingTimeInterval(1), mode: .unknown, reviewer: .unknown),
            in: registry
        )
        expectIgnored(duplicate.disposition, reason: .duplicate)

        // A reviewer-only change (GUI "Request approval" → "Approve for me", level unchanged) must also be committed.
        let switchToAutoReview = AgentObservationReducer.reduce(
            policyObservation(
                occurredAt: reducerBaseTime.addingTimeInterval(2), mode: .autoWithExceptions,
                reviewer: .autoReview,
                raw: RawApprovalPolicy(approvalPolicy: "on-request", sandboxPolicy: "workspace-write")),
            in: registry
        )
        #expect(switchToAutoReview.disposition == .applied)
        registry = switchToAutoReview.registry
        let presence = registry.presentPresences[reducerSessionID]
        #expect(presence?.approvalMode == .autoWithExceptions)
        #expect(presence?.approvalsReviewer == .autoReview)
        #expect(presence?.approvalsAutoDecided == true)

        // A late old snapshot (occurredAt earlier than the accepted value) does not roll back.
        let lateStale = AgentObservationReducer.reduce(
            policyObservation(occurredAt: reducerBaseTime.addingTimeInterval(1), mode: .autoAll, reviewer: .user),
            in: registry
        )
        expectIgnored(lateStale.disposition, reason: .stale)
        #expect(registry.presentPresences[reducerSessionID]?.approvalsReviewer == .autoReview)
    }

    @Test func codexPolicyClockIgnoresLaterUnrelatedEventsButRejectsOlderPolicy() {
        var registry = workingRegistry()
        let first = AgentObservationReducer.reduce(
            policyObservation(occurredAt: reducerBaseTime.addingTimeInterval(2), mode: .autoWithExceptions, reviewer: .autoReview), in: registry
        )
        registry = first.registry
        let live = AgentObservation(
            sessionID: reducerSessionID, occurredAt: reducerBaseTime.addingTimeInterval(100),
            observedAt: reducerBaseTime.addingTimeInterval(100), evidence: .directEvent,
            payload: .session(.descriptor(SessionDescriptorObservation(title: "latest", workingDirectory: nil)))
        )
        registry = AgentObservationReducer.reduce(live, in: registry).registry
        registry = AgentObservationReducer.reduce(
            policyObservation(occurredAt: reducerBaseTime.addingTimeInterval(3), mode: .autoWithExceptions, reviewer: .user), in: registry
        ).registry
        #expect(registry.presentPresences[reducerSessionID]?.approvalsReviewer == .user)
        let older = AgentObservationReducer.reduce(
            policyObservation(occurredAt: reducerBaseTime.addingTimeInterval(2), mode: .autoWithExceptions, reviewer: .autoReview), in: registry
        )
        expectIgnored(older.disposition, reason: .stale)
        #expect(older.registry.presentPresences[reducerSessionID]?.approvalsReviewer == .user)
    }
}
