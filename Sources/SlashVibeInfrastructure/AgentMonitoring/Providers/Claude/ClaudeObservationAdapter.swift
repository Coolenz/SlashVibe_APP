import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Stateless parser from Claude Code CLI hook events → typed `AgentObservation` (hook integration chain).
///
/// Consumes the minimal envelope delivered by the relay (payload + context + deliveryMode) and produces an observation list ordered by
/// Session→Turn→Activity dependency. The adapter does not touch the Registry,
/// register routes, or cache across frames; on schema validation failure the whole frame is rejected, recording only the frameID and not the raw data.
///
/// Claude source policy = on: `blocking` → `.writeBack`, `fireAndForget` → `.sourceOnly`.
public enum ClaudeObservationAdapter: HookObservationAdapter {
    /// Parse one frame of a Claude hook event into ordered `AgentObservation`s.
    public static func observations(
        frameID: String,
        payload: Data,
        context: HookInvocationContext,
        deliveryMode: DeliveryMode,
        observedAt: Date
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        let decoded: ClaudeHookPayload
        do {
            decoded = try ClaudeHookPayloadParser.decode(payload)
        } catch {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "undecodable payload: \(error)"))
        }

        guard let sessionID = sanitized(decoded.sessionID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "missing session_id"))
        }
        let id = SessionID(product: .claudeCode, productSessionID: sessionID)
        let occurredAt = context.capturedAt
        let evidence = AgentObservationEvidence.directEvent

        switch decoded.hookEventName {
        case "SessionStart":
            return withApprovalPolicy(.success(sessionStartObservations(id: id, payload: decoded, context: context, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "SessionEnd":
            return withApprovalPolicy(.success([makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .session(.ended))]), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "UserPromptSubmit":
            return withApprovalPolicy(turnStarted(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "PreToolUse":
            return withApprovalPolicy(toolStarted(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "PostToolUse":
            return withApprovalPolicy(toolEnded(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, failure: nil, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "PostToolUseFailure":
            return withApprovalPolicy(toolEnded(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, failure: decoded.error, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "PermissionRequest":
            return withApprovalPolicy(userInputRequested(id: id, payload: decoded, deliveryMode: deliveryMode, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "Elicitation", "ElicitationResult":
            return elicitation(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID)
        case "SubagentStart":
            return withApprovalPolicy(subagentStarted(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "SubagentStop":
            return withApprovalPolicy(subagentStopped(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "Stop":
            return withApprovalPolicy(turnCompleted(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        case "StopFailure":
            return withApprovalPolicy(turnFailed(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID), id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence)
        default:
            return .failure(HookAdapterRejection(frameID: frameID, reason: "unknown hook_event_name: \(decoded.hookEventName)"))
        }
    }

    // MARK: - Session

    private static func sessionStartObservations(
        id: SessionID,
        payload: ClaudeHookPayload,
        context: HookInvocationContext,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence
    ) -> [AgentObservation] {
        var observations: [AgentObservation] = [
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .session(.started))
        ]

        let title = sanitized(payload.sessionTitle)
        let workingDirectory = sanitized(context.cwd) ?? sanitized(payload.cwd)
        if title != nil || workingDirectory != nil {
            let descriptor = SessionDescriptorObservation(title: title, workingDirectory: workingDirectory)
            observations.append(makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .session(.descriptor(descriptor))))
        }

        if let anchor = ClaudeContextAnchor.jumpAnchor(from: context, sessionID: id.productSessionID) {
            observations.append(makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .session(.jumpAnchor(anchor))))
        }

        return observations
    }

    /// `permission_mode` is a hook common field (officially noted as not carried by every event): any
    /// event carrying this field appends a policy snapshot, and SessionStart is just the first tick. A mid-session permission
    /// mode switch (shift+tab / `/permissions` / Desktop UI) is
    /// naturally refreshed by the next event carrying the field, and the reducer absorbs duplicates idempotently. claude has no `approvals_reviewer` concept,
    /// so the reviewer is always `.unknown`.
    private static func withApprovalPolicy(
        _ base: Result<[AgentObservation], HookAdapterRejection>,
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard case var .success(observations) = base else { return base }
        guard let permissionMode = sanitized(payload.permissionMode) else { return base }
        observations.append(makeObservation(
            id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence,
            payload: .session(.approvalPolicy(
                approvalMode(permissionMode: permissionMode),
                raw: RawApprovalPolicy(approvalPolicy: permissionMode),
                reviewer: .unknown
            ))
        ))
        return .success(observations)
    }

    /// claude `permission_mode` raw value → normalized tier.
    /// default → ask for every key operation; acceptEdits → edits automatic, exceptions ask the human;
    /// bypassPermissions → fully automatic; auto → automatic inside the sandbox + escalate to ask the human (isomorphic to codex
    /// `on-request`); plan is read-only planning and not approval semantics, dontAsk semantics are unverified,
    /// and other unknown values are not guessed → unknown.
    public static func approvalMode(permissionMode: String) -> ApprovalMode {
        switch permissionMode {
        case "default": return .askAlways
        case "acceptEdits", "auto": return .autoWithExceptions
        case "bypassPermissions": return .autoAll
        default: return .unknown
        }
    }

    // MARK: - Turn

    private static func turnStarted(
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = sanitized(payload.promptID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "UserPromptSubmit missing prompt_id"))
        }
        let start = TurnStartObservation(taskPrompt: sanitized(payload.prompt))
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: .started(start)))
        ])
    }

    private static func turnCompleted(
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = sanitized(payload.promptID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "Stop missing prompt_id"))
        }
        let completion = TurnCompletionObservation(text: sanitized(payload.lastAssistantMessage))
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: .completed(completion)))
        ])
    }

    private static func turnFailed(
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = sanitized(payload.promptID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "StopFailure missing prompt_id"))
        }
        let completion = TurnCompletionObservation(text: sanitized(payload.lastAssistantMessage))
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: .failed(completion)))
        ])
    }

    // MARK: - Tool activity

    private static func toolStarted(
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = sanitized(payload.promptID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PreToolUse missing prompt_id"))
        }
        guard let activityKey = sanitized(payload.toolUseID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PreToolUse missing tool_use_id"))
        }
        guard let toolName = sanitized(payload.toolName) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PreToolUse missing tool_name"))
        }
        guard let operation = ClaudeToolOperation.operation(toolName: toolName, toolInput: payload.toolInput) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PreToolUse unresolved operation for tool_name=\(toolName)"))
        }
        let observation = ToolActivityObservation(
            activityKey: activityKey,
            update: .started(operation: operation)
        )
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .activity(turnKey: turnKey, observation: .tool(observation)))
        ])
    }

    private static func toolEnded(
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        failure: String?,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = sanitized(payload.promptID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "tool terminal missing prompt_id"))
        }
        guard let activityKey = sanitized(payload.toolUseID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "tool terminal missing tool_use_id"))
        }
        let update: ToolActivityUpdate
        if let failureText = sanitized(failure) {
            update = .failed(text: failureText)
        } else {
            update = .ended
        }
        let toolObservation = ToolActivityObservation(
            activityKey: activityKey,
            update: update
        )
        var observations = [
            makeObservation(
                id: id,
                occurredAt: occurredAt,
                observedAt: observedAt,
                evidence: evidence,
                payload: .activity(turnKey: turnKey, observation: .tool(toolObservation))
            )
        ]

        if failure == nil, payload.toolName == "AskUserQuestion" {
            guard payload.toolResponse?.value(forKey: "answers")?.object != nil
                    || payload.toolInput?.value(forKey: "answers")?.object != nil else {
                return .failure(HookAdapterRejection(
                    frameID: frameID,
                    reason: "AskUserQuestion PostToolUse missing answers"
                ))
            }
            let resolved = UserInputActivityObservation(
                requestKey: activityKey,
                kind: .question,
                update: .resolved(.questionAnswered)
            )
            observations.append(makeObservation(
                id: id,
                occurredAt: occurredAt,
                observedAt: observedAt,
                evidence: evidence,
                payload: .activity(turnKey: turnKey, observation: .userInput(resolved))
            ))
        }

        if payload.toolName == "ExitPlanMode" {
            // The user has responded (approve / deny both count) → plan approval no longer waits.
            // The coordinator has already resolved after a successful write-back, and this closes idempotently; the native approval path resolves by itself from here.
            let resolved = UserInputActivityObservation(
                requestKey: activityKey,
                kind: .planApproval,
                update: .resolved(.resolvedAtSource)
            )
            observations.append(makeObservation(
                id: id,
                occurredAt: occurredAt,
                observedAt: observedAt,
                evidence: evidence,
                payload: .activity(turnKey: turnKey, observation: .userInput(resolved))
            ))
        }

        return .success(observations)
    }

    // MARK: - Subagent turns

    private static func subagentStarted(
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let parentTurnKey = sanitized(payload.promptID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "SubagentStart missing prompt_id"))
        }
        guard let productSubagentID = sanitized(payload.agentID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "SubagentStart missing agent_id"))
        }
        let role = sanitized(payload.agentType)
        let start = TurnStartObservation(taskPrompt: nil, role: role)
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: productSubagentID, parentTurnKey: parentTurnKey, observation: .started(start)))
        ])
    }

    private static func subagentStopped(
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let parentTurnKey = sanitized(payload.promptID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "SubagentStop missing prompt_id"))
        }
        guard let productSubagentID = sanitized(payload.agentID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "SubagentStop missing agent_id"))
        }
        let completion = TurnCompletionObservation(text: sanitized(payload.lastAssistantMessage))
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: productSubagentID, parentTurnKey: parentTurnKey, observation: .completed(completion)))
        ])
    }

    // MARK: - User input (PermissionRequest)

    private static func userInputRequested(
        id: SessionID,
        payload: ClaudeHookPayload,
        deliveryMode: DeliveryMode,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = sanitized(payload.promptID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PermissionRequest missing prompt_id"))
        }
        guard let toolName = sanitized(payload.toolName) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PermissionRequest missing tool_name"))
        }
        // Temporary identity; the BridgeIngress binder rewrites it to the PreToolUse.tool_use_id that arrived first for the same turn.
        let requestKey = HookToolPermissionBinder.unboundRequestKey(frameID: frameID)
        let capability: UserInputResponseCapability = (deliveryMode == .blocking) ? .writeBack : .sourceOnly

        let request: UserInputRequestObservation
        if toolName == "AskUserQuestion" {
            guard let prompt = ClaudeQuestionPrompt.prompt(from: payload.toolInput) else {
                return .failure(HookAdapterRejection(frameID: frameID, reason: "AskUserQuestion missing structured questions"))
            }
            request = .question(
                QuestionRequestObservation(
                    anchor: .toolActivity(key: requestKey),
                    responseCapability: capability,
                    prompt: prompt
                )
            )
        } else if toolName == "ExitPlanMode" {
            // Claude Code 2.1.319 and later send `tool_input` empty and keep the plan in their own plan file
            // (design/agents/claude.md "Plan approval"): the request is built without a plan body.
            let plan = sanitized(payload.toolInput?.value(forKey: "plan")?.string)
            // The sourceOnly invariant requires options to be empty; writeBack attaches the four catalog options.
            let options: [PlanApprovalResponseOption] = (capability == .writeBack)
                ? ClaudePlanApprovalOptions.writeBackOptions : []
            request = .planApproval(
                PlanApprovalRequestObservation(
                    anchor: .toolActivity(key: requestKey, toolName: "ExitPlanMode"),
                    responseCapability: capability,
                    responseOptions: options,
                    prompt: PlanApprovalPrompt(plan: plan)
                )
            )
        } else {
            guard let prompt = ClaudeApprovalPrompt.prompt(toolName: toolName, toolInput: payload.toolInput) else {
                return .failure(HookAdapterRejection(frameID: frameID, reason: "PermissionRequest unresolved operation for tool_name=\(toolName)"))
            }
            request = .approval(
                ApprovalRequestObservation(
                    toolActivityKey: requestKey,
                    responseCapability: capability,
                    prompt: prompt
                )
            )
        }

        let observation = UserInputActivityObservation(
            requestKey: requestKey,
            kind: request.kind,
            update: .requested(request)
        )
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .activity(turnKey: turnKey, observation: .userInput(observation)))
        ])
    }

    // MARK: - MCP reminders

    private static func elicitation(
        id: SessionID,
        payload: ClaudeHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = sanitized(payload.promptID),
              let server = sanitized(payload.mcpServerName) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "elicitation missing prompt_id or mcp_server_name"))
        }
        // MCP omits mode for the original form protocol. URL requires its native ID.
        let mode = payload.mode ?? "form"
        let requestKey: String
        switch mode {
        case "form":
            // Group coordinate only: BridgeIngress gives each pending batch a fresh identity.
            requestKey = "claude-elicitation-form:\(server)"
        case "url":
            guard let elicitationID = sanitized(payload.elicitationID) else {
                return .failure(HookAdapterRejection(frameID: frameID, reason: "URL elicitation missing elicitation_id"))
            }
            // Length-prefix the server name: a ":" inside a server would otherwise
            // collide with another server/ID split of the same concatenated parts.
            requestKey = "claude-elicitation-url:\(server.utf8.count):\(server):\(elicitationID)"
        default:
            return .failure(HookAdapterRejection(frameID: frameID, reason: "unsupported elicitation mode"))
        }

        let update: UserInputActivityUpdate
        if payload.hookEventName == "Elicitation" {
            update = .requested(.userAction(UserActionRequestObservation(
                elicitationKey: requestKey,
                server: server,
                responseCapability: .sourceOnly,
                prompt: UserActionPrompt(message: "MCP needs your attention.", destination: .mainWindow)
            )))
        } else {
            guard let action = payload.action, ["accept", "decline", "cancel"].contains(action) else {
                return .failure(HookAdapterRejection(frameID: frameID, reason: "elicitation result missing or invalid action"))
            }
            // The native prompt was handled; URL accept does not imply authorization succeeded.
            update = .resolved(.resolvedAtSource)
        }
        return .success([makeObservation(
            id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence,
            payload: .activity(turnKey: turnKey, observation: .userInput(UserInputActivityObservation(
                requestKey: requestKey, kind: .userAction, update: update
            )))
        )])
    }

    // MARK: - Helpers

    private static func makeObservation(
        id: SessionID,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        payload: AgentObservationPayload
    ) -> AgentObservation {
        AgentObservation(
            sessionID: id,
            occurredAt: occurredAt,
            observedAt: observedAt,
            evidence: evidence,
            payload: payload
        )
    }

    /// Empty after trim is treated as nil; non-empty is truncated to a safe length to keep long text out of the Domain.
    static func sanitized(_ value: String?, max: Int = 1_200) -> String? {
        HookText.sanitized(value, max: max)
    }
}
