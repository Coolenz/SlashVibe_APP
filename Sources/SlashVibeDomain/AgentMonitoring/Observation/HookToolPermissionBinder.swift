import Foundation

/// The production/consumption binding of `PreToolUse` → `PermissionRequest` within the same turn.
///
/// The Claude/Codex sequence is Pre first (with `tool_use_id`), then Permission (no native id).
/// For a not-yet-bound Permission the Adapter uses a temporary requestKey with the `unbound:` prefix;
/// this binder rewrites it into the corresponding Tool's `activityKey` before route registration.
///
/// Matching: within the same session+turn, **match by (toolName, operation content)** (FIFO within a group of identical content),
/// not a pure toolName FIFO — multiple parallel PermissionRequests at the same moment come from independent relay connections,
/// and cross-connection frame arrival order is not guaranteed, so pure FIFO would mis-bind by interleaving or reject the whole frame.
///
/// **Never reject a whole frame**: when no PreToolUse is matched (parallel requests out of order, or the provider sends only
/// PermissionRequest), deliver with the `unbound:` identity kept. The writeBack capability comes from the blocking
/// deliveryMode itself (the route registers the unbound key → the corresponding relay connection), and binding is only an
/// identity enhancement; rejecting would leave the blocked relay waiting forever for a writeback, while the provider's native approval is in turn
/// masked by the blocking hook → the user has no way to approve (a deadlock measured in the parallel git fetch scenario, requiring a manual
/// stop/restart). An unbound request can be approved and written back as usual, and a late PreToolUse/PostToolUse
/// will not bind it again.
public struct HookToolPermissionBinder: Sendable {
    public struct PendingTool: Sendable, Equatable {
        public let activityKey: String
        public let toolName: String
        /// Normalized operation content (full shell command / tool name + input summary); nil = no stable identity
        /// (AskUserQuestion etc.), matched by toolName FIFO.
        public let contentKey: String?
    }

    private var pending: [String: [PendingTool]] = [:]

    public init() {}

    /// Perform the binding rewrite on the observations an adapter produced for one frame.
    /// Binding never fails: with no match the unbound identity is kept and the whole frame is delivered as usual.
    public mutating func apply(_ observations: [AgentObservation]) -> [AgentObservation] {
        var output: [AgentObservation] = []
        output.reserveCapacity(observations.count)

        for observation in observations {
            switch observation.payload {
            case .activity(let turnKey, .tool(let toolObs)):
                noteTool(sessionID: observation.sessionID, turnKey: turnKey, toolObs: toolObs)
                output.append(observation)

            case .activity(let turnKey, .userInput(let uiObs)):
                output.append(bindUserInput(observation, turnKey: turnKey, uiObs: uiObs))

            default:
                output.append(observation)
            }
        }

        return output
    }

    // MARK: - Tool lifecycle

    private mutating func noteTool(
        sessionID: SessionID,
        turnKey: String,
        toolObs: ToolActivityObservation
    ) {
        let bucket = bucketKey(sessionID: sessionID, turnKey: turnKey)
        switch toolObs.update {
        case .started(let operation):
            let toolName = Self.toolName(from: operation)
            pending[bucket, default: []].append(
                PendingTool(
                    activityKey: toolObs.activityKey,
                    toolName: toolName,
                    contentKey: Self.contentKey(operation: operation)
                )
            )

        case .ended, .failed:
            // A tool that is auto-approved and has no Permission: remove from the wait queue, to avoid a later Permission mis-binding.
            if var queue = pending[bucket] {
                queue.removeAll { $0.activityKey == toolObs.activityKey }
                pending[bucket] = queue.isEmpty ? nil : queue
            }
        }
    }

    // MARK: - Permission bind

    private mutating func bindUserInput(
        _ observation: AgentObservation,
        turnKey: String,
        uiObs: UserInputActivityObservation
    ) -> AgentObservation {
        guard case .requested(let requestObs) = uiObs.update else {
            return observation
        }

        // Already a real tool_use_id / call_id (rollout etc. bring their own id) → do not rewrite.
        // Codex plan approval uses message_id (a real id) and also early-returns here.
        guard uiObs.requestKey.hasPrefix(Self.unboundPrefix) else {
            return observation
        }

        let toolName = Self.toolName(from: requestObs)
        let contentKey = Self.contentKey(from: requestObs)
        let bucket = bucketKey(sessionID: observation.sessionID, turnKey: turnKey)
        guard var queue = pending[bucket],
              let index = queue.firstIndex(where: { candidate in
                  candidate.toolName == toolName
                      && (contentKey == nil || candidate.contentKey == contentKey)
              })
        else {
            // No matching PreToolUse: keep the unbound identity and do not reject the whole frame (see the type comment —
            // rejection = blocked relay with no writeback = provider native approval masked = user deadlock).
            return observation
        }

        let matched = queue.remove(at: index)
        pending[bucket] = queue.isEmpty ? nil : queue

        let boundRequest: UserInputRequestObservation
        switch requestObs {
        case .approval(let approval):
            boundRequest = .approval(
                ApprovalRequestObservation(
                    toolActivityKey: matched.activityKey,
                    responseCapability: approval.responseCapability,
                    prompt: approval.prompt
                )
            )
        case .question(let question):
            boundRequest = .question(
                QuestionRequestObservation(
                    anchor: .toolActivity(key: matched.activityKey),
                    responseCapability: question.responseCapability,
                    prompt: question.prompt
                )
            )
        case .planApproval(let plan):
            // Claude ExitPlanMode: match the earlier PreToolUse of the same turn with anchor.toolName,
            // rewrite anchor.key to matched.activityKey (tool_use_id), and keep toolName.
            // A Codex assistantMessage anchor is always a real id and never gets here (the unbound check has already returned).
            let boundAnchor: PlanApprovalAnchor
            switch plan.anchor {
            case .toolActivity(_, let toolName):
                boundAnchor = .toolActivity(key: matched.activityKey, toolName: toolName)
            case .assistantMessage:
                boundAnchor = plan.anchor
            }
            boundRequest = .planApproval(
                PlanApprovalRequestObservation(
                    anchor: boundAnchor,
                    responseCapability: plan.responseCapability,
                    responseOptions: plan.responseOptions,
                    prompt: plan.prompt
                )
            )
        case .userAction:
            // The userAction card's data source is only the IPC snapshot (hook not visible), and it always carries a real
            // elicitation id — the unbound guard has already returned early, so this is unreachable;
            // pass through conservatively without rewriting, consistent with the binding philosophy of "never reject a whole frame".
            return observation
        }

        let boundUI = UserInputActivityObservation(
            requestKey: matched.activityKey,
            kind: boundRequest.kind,
            update: .requested(boundRequest)
        )
        return AgentObservation(
            sessionID: observation.sessionID,
            occurredAt: observation.occurredAt,
            observedAt: observation.observedAt,
            evidence: observation.evidence,
            payload: .activity(turnKey: turnKey, observation: .userInput(boundUI))
        )
    }

    // MARK: - Helpers

    public static let unboundPrefix = "unbound:"

    public static func unboundRequestKey(frameID: String) -> String {
        unboundPrefix + frameID
    }

    private func bucketKey(sessionID: SessionID, turnKey: String) -> String {
        let product: String
        switch sessionID.product {
        case .claudeCode: product = "claudeCode"
        case .codex: product = "codex"
        case .openCode: product = "openCode"
        case .grokBot: product = "grokBot"
        }
        return "\(product)|\(sessionID.productSessionID)|\(turnKey)"
    }

    private static func toolName(from operation: AgentOperation) -> String {
        switch operation {
        case .shell:
            return "shell"
        case .tool(let name, _):
            return name
        case .mcpTool(_, let tool, _):
            // The server's ownership goes into contentKey; toolName uses the tool's own name, at the same scale as .tool.
            return tool
        case .described:
            return "described"
        }
    }

    private static func toolName(from request: UserInputRequestObservation) -> String {
        switch request {
        case .approval(let approval):
            return toolName(from: approval.prompt.operation)
        case .question:
            // AskUserQuestion / request_user_input: match the corresponding PreToolUse by a stable logical name.
            return "AskUserQuestion"
        case .planApproval(let plan):
            // Claude ExitPlanMode: match PreToolUse by anchor.toolName.
            // An assistantMessage (Codex) is always a real id and never gets here.
            return plan.anchor.toolName ?? "planApproval"
        case .userAction:
            // A hook produces no userAction (the card's data source is only the IPC snapshot); the sentinel value never
            // matches any pending tool recorded by noteTool, equivalent to keeping the unbound identity.
            return "userAction"
        }
    }

    /// Normalized operation content: full shell command / tool name + input summary. Used for
    /// exact matching of parallel same-tool requests (two different commands → different contentKey → no interleaved mis-binding; the same command → same-group
    /// FIFO).
    private static func contentKey(operation: AgentOperation) -> String? {
        switch operation {
        case .shell(let command):
            return "shell|\(command)"
        case .tool(let name, let inputSummary):
            return "tool|\(name)|\(inputSummary ?? "")"
        case .mcpTool(let server, let tool, let inputSummary):
            return "mcpTool|\(server)|\(tool)|\(inputSummary ?? "")"
        case .described(let text):
            return "described|\(text)"
        }
    }

    /// Request-side content key; a question has no stable operation identity → nil (matched by toolName FIFO).
    private static func contentKey(from request: UserInputRequestObservation) -> String? {
        switch request {
        case .approval(let approval):
            return contentKey(operation: approval.prompt.operation)
        case .question:
            return nil
        case .planApproval:
            // A plan approval has no stable operation-content identity, matched by toolName FIFO (same as AskUserQuestion).
            return nil
        case .userAction:
            // Same as the userAction comment of toolName(request:): unreachable, no stable operation identity.
            return nil
        }
    }
}
