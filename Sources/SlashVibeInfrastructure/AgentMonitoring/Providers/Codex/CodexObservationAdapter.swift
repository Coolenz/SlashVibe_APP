import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Stateless parser from Codex CLI hook events → typed `AgentObservation` (hook integration chain).
///
/// Consumes the minimal envelope delivered by the relay (payload + context + deliveryMode) and produces an observation list ordered by
/// Session→Turn→Activity dependency. The adapter does not touch the Registry,
/// register routes, or cache across frames; on schema validation failure the whole frame is rejected, recording only the frameID and not the raw data.
///
/// Codex source policy = on: `blocking` → `.writeBack`, `fireAndForget` → `.sourceOnly`.
///
/// Key differences from Claude:
/// - The turn identifier uses `turn_id` (not `prompt_id`).
/// - PermissionRequest has `turn_id` but no `tool_use_id`; the adapter first emits a temporary `unbound:`
///   requestKey, which BridgeIngress's `HookToolPermissionBinder` binds to the PreToolUse of the same turn that arrived first
///   PreToolUse.`tool_use_id`.
/// - No Elicitation / AskUserQuestion; PermissionRequest is always an approval.
/// - No StopFailure; Stop is always turn.completed.
/// - PreCompact / PostCompact have no corresponding observation type yet and return an empty list (not a rejection).
public enum CodexObservationAdapter: HookObservationAdapter {
    /// Parse one frame of a Codex hook event into ordered `AgentObservation`s.
    public static func observations(
        frameID: String,
        payload: Data,
        context: HookInvocationContext,
        deliveryMode: DeliveryMode,
        observedAt: Date
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        let decoded: CodexHookPayload
        do {
            decoded = try CodexHookPayloadParser.decode(payload)
        } catch {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "undecodable payload: \(error)"))
        }

        guard let sessionID = HookText.sanitized(decoded.sessionID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "missing session_id"))
        }
        let id = SessionID(product: .codex, productSessionID: sessionID)
        let occurredAt = context.capturedAt
        let evidence = AgentObservationEvidence.directEvent

        // The Codex app's ambient suggestion (daily recommendation) background sessions write no rollout,
        // and their hook frames never carry transcript_path (all events of a real session always carry it; see
        // the cross-validation of in-run capture and third-party bridge logs). Such frames are ignored
        // as a whole (an empty list, not a rejection, same as PreCompact), preventing the island from showing a ghost card that never ends.
        if HookText.sanitized(decoded.transcriptPath) == nil {
            return .success([])
        }

        switch decoded.hookEventName {
        case "SessionStart":
            return .success(sessionStartObservations(id: id, payload: decoded, context: context, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence))
        case "SessionEnd":
            return .success([makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .session(.ended))])
        case "UserPromptSubmit":
            return turnStarted(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID)
        case "PreToolUse":
            return toolStarted(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID)
        case "PostToolUse":
            return toolEnded(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID)
        case "PermissionRequest":
            return userInputRequested(id: id, payload: decoded, deliveryMode: deliveryMode, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID)
        case "SubagentStart":
            return subagentStarted(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID)
        case "SubagentStop":
            return subagentStopped(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID)
        case "Stop":
            return turnCompleted(id: id, payload: decoded, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, frameID: frameID)
        case "PreCompact", "PostCompact":
            return .success([])
        default:
            return .failure(HookAdapterRejection(frameID: frameID, reason: "unknown hook_event_name: \(decoded.hookEventName)"))
        }
    }

    // MARK: - Session

    private static func sessionStartObservations(
        id: SessionID,
        payload: CodexHookPayload,
        context: HookInvocationContext,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence
    ) -> [AgentObservation] {
        var observations: [AgentObservation] = [
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .session(.started))
        ]

        let workingDirectory = HookText.sanitized(context.cwd) ?? HookText.sanitized(payload.cwd)
        if let workingDirectory {
            let descriptor = SessionDescriptorObservation(title: nil, workingDirectory: workingDirectory)
            observations.append(makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .session(.descriptor(descriptor))))
        }

        // Terminal anchor (tmux / iTerm / Apple Terminal / tty): terminal identity is a session-level fact,
        // and the env replay snapshot is stable. The GUI deep link is not derived here — the session form is determined
        // when rollout discovery registers it (SessionSurface), and the deep-link anchor and the hook lane yield, consuming the form field uniformly.
        if let anchor = TerminalContextAnchor.jumpAnchor(from: context) {
            observations.append(makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .session(.jumpAnchor(anchor))))
        }

        return observations
    }

    // MARK: - Turn

    /// Subagent events carry `agent_id`, while main-turn events have only `turn_id`.
    /// When `agent_id` is used as the turnKey, subagent events route to the subagent turn created by PostToolUse(spawn_agent).
    private static func resolveTurnKey(_ payload: CodexHookPayload) -> String? {
        if let agentID = HookText.sanitized(payload.agentID) { return agentID }
        return HookText.sanitized(payload.turnID)
    }

    private static func turnStarted(
        id: SessionID,
        payload: CodexHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = resolveTurnKey(payload) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "UserPromptSubmit missing turn_id"))
        }
        let start = TurnStartObservation(taskPrompt: sanitizedPrompt(payload.prompt))
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: .started(start)))
        ])
    }

    private static func turnCompleted(
        id: SessionID,
        payload: CodexHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = resolveTurnKey(payload) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "Stop missing turn_id"))
        }
        let completion = TurnCompletionObservation(text: HookText.sanitized(payload.lastAssistantMessage))
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: turnKey, parentTurnKey: nil, observation: .completed(completion)))
        ])
    }

    /// Main-turn prompt: keeps the original text (including the harness attachment wrapping, interpreted at display time by the App layer's
    /// `AgentUserPromptDisplay`), applying only generic sanitize.
    private static func sanitizedPrompt(_ value: String?) -> String? {
        HookText.sanitized(value)
    }

    // MARK: - Tool activity

    private static func toolStarted(
        id: SessionID,
        payload: CodexHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = resolveTurnKey(payload) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PreToolUse missing turn_id"))
        }
        guard let activityKey = HookText.sanitized(payload.toolUseID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PreToolUse missing tool_use_id"))
        }
        guard let toolName = HookText.sanitized(payload.toolName) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PreToolUse missing tool_name"))
        }
        guard let operation = CodexToolOperation.operation(toolName: toolName, toolInput: payload.toolInput) else {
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
        payload: CodexHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = resolveTurnKey(payload) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PostToolUse missing turn_id"))
        }
        guard let activityKey = HookText.sanitized(payload.toolUseID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PostToolUse missing tool_use_id"))
        }
        let observation = ToolActivityObservation(
            activityKey: activityKey,
            update: .ended
        )
        var observations = [
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .activity(turnKey: turnKey, observation: .tool(observation)))
        ]

        // The tool_response of the spawn_agent PostToolUse contains agent_id;
        // based on it, emit the subagent turn start (parentTurnKey = current turn_id).
        if HookText.sanitized(payload.toolName) == "spawn_agent",
           let toolResponse = payload.toolResponse,
           let agentID = HookText.sanitized(toolResponse.parsed.value(forKey: "agent_id")?.string),
           let taskMessage = HookText.sanitized(payload.toolInput?.value(forKey: "message")?.string) {
            let start = TurnStartObservation(taskPrompt: taskMessage, role: nil)
            observations.append(
                makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: agentID, parentTurnKey: turnKey, observation: .started(start)))
            )
        }

        return .success(observations)
    }

    // MARK: - Subagent turns

    private static func subagentStarted(
        id: SessionID,
        payload: CodexHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let productSubagentID = HookText.sanitized(payload.agentID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "SubagentStart missing agent_id"))
        }
        let role = HookText.sanitized(payload.agentType)
        // parentTurnKey = payload.turn_id: SubagentStart fires in the parent turn's context,
        // and turn_id is the parent turn ID. If the turn was already created by PostToolUse(spawn_agent), the reducer
        // only fills in the role; if the turn does not exist, this parentTurnKey is used to create the subagent turn (not a main turn).
        let parentTurnKey = HookText.sanitized(payload.turnID)
        let start = TurnStartObservation(taskPrompt: nil, role: role)
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: productSubagentID, parentTurnKey: parentTurnKey, observation: .started(start)))
        ])
    }

    private static func subagentStopped(
        id: SessionID,
        payload: CodexHookPayload,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let productSubagentID = HookText.sanitized(payload.agentID) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "SubagentStop missing agent_id"))
        }
        let completion = TurnCompletionObservation(text: HookText.sanitized(payload.lastAssistantMessage))
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .turn(turnKey: productSubagentID, parentTurnKey: nil, observation: .completed(completion)))
        ])
    }

    // MARK: - User input (PermissionRequest)

    private static func userInputRequested(
        id: SessionID,
        payload: CodexHookPayload,
        deliveryMode: DeliveryMode,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        frameID: String
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let turnKey = resolveTurnKey(payload) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PermissionRequest missing turn_id"))
        }
        guard let toolName = HookText.sanitized(payload.toolName) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PermissionRequest missing tool_name"))
        }
        guard let operation = CodexToolOperation.operation(toolName: toolName, toolInput: payload.toolInput) else {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "PermissionRequest unresolved operation for tool_name=\(toolName)"))
        }
        // Temporary identity; the BridgeIngress binder rewrites it to the PreToolUse.tool_use_id that arrived first for the same turn.
        let requestKey = HookToolPermissionBinder.unboundRequestKey(frameID: frameID)
        let capability: UserInputResponseCapability = (deliveryMode == .blocking) ? .writeBack : .sourceOnly
        let reason = HookText.sanitized(payload.toolInput?.value(forKey: "description")?.string)
        let prompt = ApprovalPrompt(operation: operation, reason: reason)
        let request: UserInputRequestObservation = .approval(
            ApprovalRequestObservation(
                toolActivityKey: requestKey,
                responseCapability: capability,
                prompt: prompt
            )
        )

        let observation = UserInputActivityObservation(
            requestKey: requestKey,
            kind: request.kind,
            update: .requested(request)
        )
        return .success([
            makeObservation(id: id, occurredAt: occurredAt, observedAt: observedAt, evidence: evidence, payload: .activity(turnKey: turnKey, observation: .userInput(observation)))
        ])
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
}
