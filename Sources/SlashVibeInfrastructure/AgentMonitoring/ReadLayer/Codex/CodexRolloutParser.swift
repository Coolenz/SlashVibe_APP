import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Session metadata of a Codex rollout file (assembled from the manifest entry of the threads persisted index source + line
/// facts, without parsing the rollout first line).
public struct CodexRolloutSessionMeta: Sendable, Equatable {
    public var threadID: String
    public var cwd: String?
    public var transcriptPath: String
    /// Session creation time (threads `created_at`); nil when missing (the claim synthesizing session-started
    /// falls back to now).
    public var startedAt: Date?
    /// The subagent marker bit is reserved for in-line ownership semantics (threads rows are already filtered on the source side, and manifest discovery is always nil).
    public var parentThreadID: String?
    /// Session display name (threads `name ?? title`, continuously refreshed by the manifest stream).
    public var title: String?

    public init(threadID: String, cwd: String?, transcriptPath: String, startedAt: Date? = nil,
                parentThreadID: String? = nil, title: String? = nil) {
        self.threadID = threadID
        self.cwd = cwd
        self.transcriptPath = transcriptPath
        self.startedAt = startedAt
        self.parentThreadID = parentThreadID
        self.title = title
    }
}

/// Stateless parser from Codex.app rollout JSONL → typed `AgentObservation` (persisted integration).
///
/// Consumes a single JSONL line + session meta and produces ordered `[AgentObservation]`, always carrying
/// `evidence = .persistedRecord`, with UserInput requests always carrying `responseCapability = .sourceOnly`
/// (persisted never has a route). Returns empty on schema validation failure or missing identity, without throwing or recording raw data.
///
/// turnKey normalization: `task_started` / `turn_context` / `task_complete` carry `turn_id` in the payload
/// and use it directly as the turnKey; `item_completed` tool entries prefer the envelope `turn_id`.
/// Other messages and model-level tool activity use the `currentTurnKey` passed in by `CodexRolloutIngress` (from the most recent
/// `task_started`). So this type remains a stateless pure function, and turnKey state belongs to `CodexRolloutIngress`.
public enum CodexRolloutParser {

    /// Output of one parse: observations + an optional turnKey update signal (when non-nil `CodexRolloutIngress` updates currentTurnKey)
    /// + an optional questionCallID registration signal (when non-nil `CodexRolloutIngress` records that call_id as request_user_input).
    public struct Output: Sendable {
        public let observations: [AgentObservation]
        public let turnKeyUpdate: String?
        public let registeredQuestionCallID: String?
        public init(observations: [AgentObservation] = [], turnKeyUpdate: String? = nil, registeredQuestionCallID: String? = nil) {
            self.observations = observations
            self.turnKeyUpdate = turnKeyUpdate
            self.registeredQuestionCallID = registeredQuestionCallID
        }
    }

    /// Parse one rollout JSONL line into output. `currentTurnKey` is maintained by `CodexRolloutIngress` and may be nil.
    /// `questionCallIDs` is maintained by `CodexRolloutIngress` and records the call_ids known to be request_user_input.
    public static func parse(
        line: String,
        session: CodexRolloutSessionMeta,
        observedAt: Date,
        currentTurnKey: String?,
        questionCallIDs: Set<String> = []
    ) -> Output {
        guard let object = JSONLineParser.jsonObject(from: line) else { return Output() }
        // Subagent rollout file: use parentThreadID as the SessionID (consistent with bridge ingress),
        // threadID as the subagent turnKey; parentTurnKey is set to parentThreadID (best-effort association).
        let sessionID = SessionID(
            product: .codex,
            productSessionID: session.parentThreadID ?? session.threadID
        )
        let parentTurnKey = session.parentThreadID
        let occurredAt = parseTimestamp(object["timestamp"]) ?? observedAt
        let evidence: AgentObservationEvidence = .persistedRecord

        switch object["type"] as? String {
        case "session_meta":
            return Output(observations: sessionMetaObservations(
                sessionID: sessionID, session: session, occurredAt: occurredAt,
                observedAt: observedAt, evidence: evidence))
        case "turn_context":
            // The policy snapshot is emitted only for the main thread: `never` / `read-only` of child threads (including the Guardian review thread)
            // are not user session tiers, and mixing them in would misjudge the hang judgment as autoAll.
            guard parentTurnKey == nil else { return Output() }
            return Output(observations: approvalPolicyObservations(
                payload: object["payload"] as? [String: Any],
                sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                evidence: evidence))
        case "event_msg":
            return eventMessageOutput(
                object: object, sessionID: sessionID, occurredAt: occurredAt,
                observedAt: observedAt, evidence: evidence, currentTurnKey: currentTurnKey,
                parentTurnKey: parentTurnKey)
        case "response_item":
            return responseItemOutput(
                object: object, sessionID: sessionID, occurredAt: occurredAt,
                observedAt: observedAt, evidence: evidence, currentTurnKey: currentTurnKey,
                parentTurnKey: parentTurnKey, questionCallIDs: questionCallIDs)
        default:
            return Output()
        }
    }

    // MARK: - session_meta

    private static func sessionMetaObservations(
        sessionID: SessionID, session: CodexRolloutSessionMeta,
        occurredAt: Date, observedAt: Date, evidence: AgentObservationEvidence
    ) -> [AgentObservation] {
        // Persisted session creation goes only through ingress's `AgentPresenceClaim`; the parser replaying
        // session_meta only fills in descriptor fields and cannot bypass the discovery predicate to create a bare started.
        let descriptor = SessionDescriptorObservation(title: session.title, workingDirectory: session.cwd)
        return [
            make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                 evidence: evidence, payload: .session(.descriptor(descriptor)))
        ]
    }

    // MARK: - event_msg

    private static func eventMessageOutput(
        object: [String: Any], sessionID: SessionID, occurredAt: Date,
        observedAt: Date, evidence: AgentObservationEvidence, currentTurnKey: String?,
        parentTurnKey: String?
    ) -> Output {
        let payload = object["payload"] as? [String: Any] ?? [:]
        let timestamp = occurredAt
        switch payload["type"] as? String {
        case "task_started", "turn_started":
            guard let turnID = JSONLineParser.nonEmptyString(payload["turn_id"]) else { return Output() }
            return Output(observations: [
                make(sessionID: sessionID, occurredAt: timestamp, observedAt: observedAt,
                     evidence: evidence, payload: .turn(turnKey: turnID, parentTurnKey: parentTurnKey, observation: .started(TurnStartObservation())))
            ], turnKeyUpdate: turnID)
        case "user_message":
            guard let turnKey = currentTurnKey,
                  let message = JSONLineParser.nonEmptyString(payload["message"]) else { return Output() }
            return Output(observations: [
                make(sessionID: sessionID, occurredAt: timestamp, observedAt: observedAt,
                     evidence: evidence,
                     payload: .turn(turnKey: turnKey, parentTurnKey: parentTurnKey, observation: .started(TurnStartObservation(taskPrompt: sanitizedPrompt(message)))))
            ])
        case "agent_message":
            guard let turnKey = currentTurnKey,
                  let message = JSONLineParser.nonEmptyString(payload["message"]) else { return Output() }
            return Output(observations: [
                make(sessionID: sessionID, occurredAt: timestamp, observedAt: observedAt,
                     evidence: evidence,
                     payload: .turn(turnKey: turnKey, parentTurnKey: parentTurnKey, observation: .progress(TurnProgressObservation(text: message))))
            ])
        case "item_completed":
            return itemCompletedOutput(
                payload: payload, sessionID: sessionID, occurredAt: occurredAt,
                observedAt: observedAt, evidence: evidence, currentTurnKey: currentTurnKey,
                parentTurnKey: parentTurnKey)
        case "task_complete", "turn_complete":
            let turnKey = JSONLineParser.nonEmptyString(payload["turn_id"]) ?? currentTurnKey
            guard let turnKey else { return Output() }
            // A non-empty error object (upstream TurnCompleteEvent.error) = the source side has judged the turn
            // failed (safety-policy termination / rate limit / stream disconnect, etc., with the cause noted in codex_error_info).
            // Upstream itself reduces by error.is_some → TurnStatus::Failed; and the rollout does not persist
            // a separate transient error event, so this field is the sole carrier of the failure signal. Missing it would leave
            // a safety-terminated turn forever in working / misclassified as completed.
            let observation: TurnObservation
            if let error = payload["error"] as? [String: Any] {
                observation = .failed(TurnCompletionObservation(
                    text: JSONLineParser.nonEmptyString(error["message"])))
            } else {
                let text = JSONLineParser.nonEmptyString(payload["last_agent_message"])
                observation = .completed(TurnCompletionObservation(text: text))
            }
            return Output(observations: [
                make(sessionID: sessionID, occurredAt: timestamp, observedAt: observedAt,
                     evidence: evidence,
                     payload: .turn(turnKey: turnKey, parentTurnKey: parentTurnKey, observation: observation))
            ], turnKeyUpdate: JSONLineParser.nonEmptyString(payload["turn_id"]))
        case "turn_aborted":
            guard let turnKey = currentTurnKey else { return Output() }
            return Output(observations: [
                make(sessionID: sessionID, occurredAt: timestamp, observedAt: observedAt,
                     evidence: evidence,
                     payload: .turn(turnKey: turnKey, parentTurnKey: parentTurnKey, observation: .aborted(TurnCompletionObservation(text: nil))))
            ])
        case "thread_settings_applied":
            // Same as turn_context: child threads do not report the session tier (see the guard note above).
            guard parentTurnKey == nil else { return Output() }
            return Output(observations: approvalPolicyObservations(
                payload: payload["thread_settings"] as? [String: Any],
                sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                evidence: evidence))
        default:
            // Deliberately do not handle the legacy event_msg tool/approval variants (exec_command_begin/_end,
            // patch_apply_begin/_end, mcp_tool_call_begin/_end, web_search_begin/_end, 
            // dynamic_tool_call_request/_response, request_user_input, elicitation_request, 
            // exec_approval_request, apply_patch_approval_request, request_permissions, 
            // token_count, agent_reasoning, etc.). Model-level tool / userInput go through
            // `response_item` (see responseItemOutput), and tool-family completion events go through
            // `item_completed` (see itemCompletedOutput); legacy variants are no longer supported.
            // 0.149+ Reasoning entries continue to be ignored, and Extension entries consume the tool terminal state.
            return Output()
        }
    }

    // MARK: - Approval policy snapshot (turn_context / thread_settings_applied)

    /// Extract an approval-tier snapshot from the policy object, producing a session-level observation (does not create a session; merged on the reducer side).
    /// The payload of `turn_context` carries `approval_policy` + `sandbox_policy{type}` +
    /// `approvals_reviewer` at the top level; `thread_settings_applied` passes a `thread_settings` object, with the sandbox taken from
    /// `active_permission_profile.id`. The reviewer is refreshed on the same tick as the tier (the two middle GUI tiers differ on the wire
    /// only by reviewer).
    private static func approvalPolicyObservations(
        payload: [String: Any]?,
        sessionID: SessionID,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence
    ) -> [AgentObservation] {
        guard let payload,
              let approvalPolicy = JSONLineParser.nonEmptyString(payload["approval_policy"]) else {
            return []
        }
        let sandboxPolicy = sandboxPolicyString(from: payload)
        return [
            make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                 evidence: evidence,
                 payload: .session(.approvalPolicy(
                    codexApprovalMode(approvalPolicy: approvalPolicy),
                    raw: RawApprovalPolicy(approvalPolicy: approvalPolicy, sandboxPolicy: sandboxPolicy),
                    reviewer: codexApprovalsReviewer(payload["approvals_reviewer"])
                 )),
                 orderingStream: .approvalPolicy)
        ]
    }

    /// `sandbox_policy.type` (turn_context) or `active_permission_profile.id`
    /// with the leading `:` stripped (thread_settings_applied); nil if neither is present.
    private static func sandboxPolicyString(from payload: [String: Any]) -> String? {
        if let sandbox = payload["sandbox_policy"] as? [String: Any],
           let type = JSONLineParser.nonEmptyString(sandbox["type"]) {
            return type
        }
        if let profile = payload["active_permission_profile"] as? [String: Any],
           let id = JSONLineParser.nonEmptyString(profile["id"]) {
            return id.hasPrefix(":") ? String(id.dropFirst()) : id
        }
        return nil
    }

    /// codex `approval_policy` raw value → normalized tier.
    /// untrusted → ask for every command; on-request/on-failure → the agent judges and asks the human for exceptions;
    /// never → fully automatic (YOLO); others (including unknown values beyond case variants) → unknown, not guessed.
    public static func codexApprovalMode(approvalPolicy: String) -> ApprovalMode {
        switch approvalPolicy {
        case "untrusted": return .askAlways
        case "on-request", "on-failure": return .autoWithExceptions
        case "never": return .autoAll
        default: return .unknown
        }
    }

    /// codex `approvals_reviewer` raw value → normalized arbiter.
    /// user → human decides (GUI "Request approval"); auto_review → Guardian decides automatically (GUI "Help me approve",
    /// a blocking hook card would hang it); unreadable or unknown values → unknown, not guessed.
    public static func codexApprovalsReviewer(_ raw: Any?) -> ApprovalsReviewer {
        switch JSONLineParser.nonEmptyString(raw) {
        case "user": return .user
        case "auto_review": return .autoReview
        default: return .unknown
        }
    }

    // MARK: - item_completed (Codex CLI ≥ 0.149 envelope)

    /// Unified envelope of rollout `event_msg` since Codex CLI 0.149: the `user_message` / `agent_message`
    /// events are replaced by `item_completed` + typed items (provider-agnostic, with the official and third-party relays
    /// having the same shape). Two kinds of content are consumed:
    /// - `UserMessage` → main-turn prompt (coexisting with the old-envelope `user_message` as a dual envelope).
    /// - `AgentMessage` → turn progress (coexisting with the old-envelope `agent_message` as a dual envelope); `phase` distinguishes
    ///   `commentary` (interim replies between tool calls) from `final_answer`, but phase does not land in the
    ///   Domain — the terminal text is carried by `task_complete.last_agent_message`.
    /// - `CommandExecution` / `FileChange` / `McpToolCall` / `Extension` → tool terminal state
    ///   (`status: "failed"` → `.failed`, others → `.ended`). Since 0.158 code-mode, the
    ///   model-level `custom_tool_call(_output)` only describes the JS wrapper, and each inner tool call lands in this entry with an
    ///   `exec-<uuid>` id, in the same namespace as the hook `PreToolUse.tool_use_id`,
    ///   making it the sole rollout carrier of command end (in the 0.149–0.157 era this entry was
    ///   redundant with the model-level pair for the same id and so was not consumed before; `Reasoning` chain-of-thought is still not handled).
    private static func itemCompletedOutput(
        payload: [String: Any], sessionID: SessionID, occurredAt: Date,
        observedAt: Date, evidence: AgentObservationEvidence, currentTurnKey: String?,
        parentTurnKey: String?
    ) -> Output {
        guard let item = payload["item"] as? [String: Any],
              let itemType = JSONLineParser.nonEmptyString(item["type"]) else { return Output() }
        switch itemType {
        case "CommandExecution", "FileChange", "McpToolCall", "Extension":
            return toolItemCompletionOutput(
                item: item, envelopeTurnID: JSONLineParser.nonEmptyString(payload["turn_id"]),
                sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                evidence: evidence, currentTurnKey: currentTurnKey)
        case "UserMessage":
            guard let turnKey = currentTurnKey,
                  let message = joinedItemText(item["content"]) else { return Output() }
            // Async-question answer message (marker envelope): reduced per question back to the corresponding question request, not treated as a user prompt.
            if let answerObservations = asyncQuestionAnswerObservations(
                envelopeText: message, sessionID: sessionID, occurredAt: occurredAt,
                observedAt: observedAt, evidence: evidence, turnKey: turnKey,
                parentTurnKey: parentTurnKey
            ) {
                return Output(observations: answerObservations)
            }
            return Output(observations: [
                make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                     evidence: evidence,
                     payload: .turn(turnKey: turnKey, parentTurnKey: parentTurnKey,
                        observation: .started(TurnStartObservation(taskPrompt: sanitizedPrompt(message)))))
            ])
        case "AgentMessage":
            guard let turnKey = currentTurnKey,
                  let message = joinedItemText(item["content"]) else { return Output() }
            // Async question (delivery=async + questions): the questions are delivered with the message entry, creating a question request,
            // no longer treated as ordinary turn progress (the card face carries the question text).
            if let questionObservations = asyncQuestionObservations(
                item: item, sessionID: sessionID, occurredAt: occurredAt,
                observedAt: observedAt, evidence: evidence, turnKey: turnKey,
                parentTurnKey: parentTurnKey
            ) {
                return Output(observations: questionObservations)
            }
            return Output(observations: [
                make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                     evidence: evidence,
                     payload: .turn(turnKey: turnKey, parentTurnKey: parentTurnKey,
                        observation: .progress(TurnProgressObservation(text: message))))
            ])
        default:
            return Output()
        }
    }

    /// Completion entry of a tool-family item → tool terminal observation. turnKey prefers the envelope's
    /// `turn_id` (same source as `task_started`), falling back to `currentTurnKey` if absent; nothing is emitted when there is no id or
    /// both sources are missing. Detail of stderr / exit_code of failed entries is not extracted yet,
    /// and `text: nil` takes the "failed with no readable summary" semantics. If the row was created earlier by hook Pre it is closed in place,
    /// and when the hook frame is missing the reducer's terminalsWaitingForStart covers out-of-order arrival.
    private static func toolItemCompletionOutput(
        item: [String: Any], envelopeTurnID: String?, sessionID: SessionID,
        occurredAt: Date, observedAt: Date, evidence: AgentObservationEvidence,
        currentTurnKey: String?
    ) -> Output {
        guard let activityKey = JSONLineParser.nonEmptyString(item["id"]) else { return Output() }
        guard let turnKey = envelopeTurnID ?? currentTurnKey else { return Output() }
        let update: ToolActivityUpdate =
            JSONLineParser.nonEmptyString(item["status"]) == "failed"
            ? .failed(text: nil)
            : .ended
        return Output(observations: [
            make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                 evidence: evidence,
                 payload: .activity(turnKey: turnKey, observation: .tool(
                    ToolActivityObservation(activityKey: activityKey, update: update))))
        ])
    }

    /// When the `AgentMessage` of `item_completed` carries `delivery=async` + `questions`,
    /// build a message-anchored question request. Each question key = the desktop wire identity string (see `CodexAsyncQuestionParser`),
    /// and options follow the tool contract of "suggestions + free text always allowed": a freeform option is appended at the end.
    private static func asyncQuestionObservations(
        item: [String: Any], sessionID: SessionID, occurredAt: Date,
        observedAt: Date, evidence: AgentObservationEvidence, turnKey: String,
        parentTurnKey: String?
    ) -> [AgentObservation]? {
        guard (item["delivery"] as? String) == "async",
              let itemID = JSONLineParser.nonEmptyString(item["id"]),
              let rawQuestions = item["questions"] as? [[String: Any]],
              !rawQuestions.isEmpty else {
            return nil
        }
        var items: [QuestionItemObservation] = []
        for (index, raw) in rawQuestions.enumerated() {
            guard let title = JSONLineParser.nonEmptyString(raw["title"]) else { continue }
            let rawOptions = raw["options"] as? [String] ?? []
            let mode: QuestionAnswerModeObservation
            if rawOptions.isEmpty {
                mode = .freeText
            } else {
                var options = rawOptions.compactMap { JSONLineParser.nonEmptyString($0) }
                    .map { label in
                        QuestionOptionObservation(
                            optionKey: label, label: label,
                            description: nil, allowsFreeform: false)
                    }
                options.append(QuestionOptionObservation(
                    optionKey: CodexAsyncQuestionParser.freeformOptionKey, label: "Other",
                    description: nil, allowsFreeform: true))
                mode = .singleChoice(options: options)
            }
            items.append(QuestionItemObservation(
                questionKey: CodexAsyncQuestionParser.questionKey(messageItemID: itemID, index: index),
                header: nil,
                text: title,
                answerMode: mode))
        }
        guard !items.isEmpty else { return nil }
        let request = UserInputRequestObservation.question(
            QuestionRequestObservation(
                anchor: .assistantMessage(key: itemID),
                responseCapability: .sourceOnly,
                prompt: QuestionPromptObservation(context: nil, questions: items)))
        return [
            make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                 evidence: evidence,
                 payload: .activity(turnKey: turnKey,
                    observation: .userInput(UserInputActivityObservation(
                        requestKey: itemID, kind: .question, update: .requested(request)))))
        ]
    }

    /// When the user message text is a marker envelope, group by the question identity in the envelope (the embedded message entry id) and reduce
    /// back to the corresponding question request. Non-envelope text returns nil (taking the ordinary user-message branch).
    private static func asyncQuestionAnswerObservations(
        envelopeText: String, sessionID: SessionID, occurredAt: Date,
        observedAt: Date, evidence: AgentObservationEvidence, turnKey: String,
        parentTurnKey: String?
    ) -> [AgentObservation]? {
        guard let envelopeAnswers = CodexAsyncQuestionParser.parseEnvelope(envelopeText) else {
            return nil
        }
        var byItemID: [String: [QuestionAnswersObservation.Answer]] = [:]
        for envelope in envelopeAnswers {
            guard let itemID = CodexAsyncQuestionParser.messageItemID(fromQuestionKey: envelope.questionKey) else {
                continue
            }
            byItemID[itemID, default: []].append(
                QuestionAnswersObservation.Answer(
                    questionKey: envelope.questionKey, answer: envelope.answer))
        }
        guard !byItemID.isEmpty else { return nil }
        return byItemID.map { itemID, answers in
            make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                 evidence: evidence,
                 payload: .activity(turnKey: turnKey,
                    observation: .userInput(UserInputActivityObservation(
                        requestKey: itemID, kind: .question,
                        update: .questionAnswers(QuestionAnswersObservation(answers: answers))))))
        }
    }

    /// Concatenate all `text` fields of the `item.content` array: `UserMessage` entries have `type:"text"`,
    /// `AgentMessage` entries have `type:"Text"` — only the `text` field itself is recognized, and image and other text-less entries
    /// naturally come up empty.
    private static func joinedItemText(_ content: Any?) -> String? {
        guard let items = content as? [[String: Any]] else { return nil }
        return JSONLineParser.nonEmptyString(
            items.compactMap { $0["text"] as? String }.joined())
    }

    // MARK: - response_item

    private static func responseItemOutput(
        object: [String: Any], sessionID: SessionID, occurredAt: Date,
        observedAt: Date, evidence: AgentObservationEvidence, currentTurnKey: String?,
        parentTurnKey: String?, questionCallIDs: Set<String>
    ) -> Output {
        let payload = object["payload"] as? [String: Any] ?? [:]
        switch payload["type"] as? String {
        case "function_call", "custom_tool_call":
            return functionCallOutput(
                payload: payload, sessionID: sessionID, occurredAt: occurredAt,
                observedAt: observedAt, evidence: evidence, currentTurnKey: currentTurnKey,
                parentTurnKey: parentTurnKey)
        case "function_call_output", "custom_tool_call_output", "tool_search_output":
            guard let turnKey = currentTurnKey, let callID = JSONLineParser.nonEmptyString(payload["call_id"]) else {
                return Output()
            }
            // If the call_id is the output of request_user_input, emit question resolved rather than tool ended.
            if questionCallIDs.contains(callID) {
                let observation = UserInputActivityObservation(
                    requestKey: callID, kind: .question,
                    update: .resolved(.questionAnswered))
                return Output(observations: [
                    make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                         evidence: evidence,
                         payload: .activity(turnKey: turnKey,
                            observation: .userInput(observation)))
                ])
            }
            let observation = ToolActivityObservation(
                activityKey: callID, update: .ended)
            var observations: [AgentObservation] = [
                make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                     evidence: evidence,
                     payload: .activity(turnKey: turnKey,
                        observation: .tool(observation)))
            ]
            // The output of spawn_agent contains agent_id → emit the subagent turn start
            if let agentID = parseAgentID(from: payload["output"]) {
                let start = TurnStartObservation(taskPrompt: nil, role: nil)
                observations.append(
                    make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                         evidence: evidence,
                         payload: .turn(turnKey: agentID, parentTurnKey: turnKey,
                            observation: .started(start))))
            }
            return Output(observations: observations)
        case "message":
            return messageOutput(
                payload: payload, sessionID: sessionID, occurredAt: occurredAt,
                observedAt: observedAt, evidence: evidence, currentTurnKey: currentTurnKey,
                parentTurnKey: parentTurnKey)
        default:
            return Output()
        }
    }

    // MARK: - message (plan approval)

    /// Create a message-anchored plan approval request only from a complete `<proposed_plan>` of `role=assistant`
    /// (sourceOnly, no route). developer / user templates are ignored —
    /// developer base_instructions may contain `<proposed_plan>` example snippets that must not be misjudged.
    private static func messageOutput(
        payload: [String: Any], sessionID: SessionID, occurredAt: Date,
        observedAt: Date, evidence: AgentObservationEvidence, currentTurnKey: String?,
        parentTurnKey: String?
    ) -> Output {
        guard JSONLineParser.nonEmptyString(payload["role"]) == "assistant",
              let messageID = JSONLineParser.nonEmptyString(payload["id"]),
              let turnKey = currentTurnKey,
              let plan = extractProposedPlan(from: payload["content"]) else {
            return Output()
        }
        let request = UserInputRequestObservation.planApproval(
            PlanApprovalRequestObservation(
                anchor: .assistantMessage(key: messageID),
                responseCapability: .sourceOnly,
                responseOptions: [],
                prompt: PlanApprovalPrompt(plan: plan)
            ))
        return Output(observations: [
            make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                 evidence: evidence,
                 payload: .activity(turnKey: turnKey,
                    observation: .userInput(UserInputActivityObservation(
                        requestKey: messageID, kind: .planApproval, update: .requested(request)))))
        ])
    }

    /// Concatenate all `text` from the `content` array and extract the content between the first `<proposed_plan>...</proposed_plan>`
    /// (trimming leading and trailing whitespace). Returns nil when there is no tag or the content is empty.
    private static func extractProposedPlan(from content: Any?) -> String? {
        guard let items = content as? [[String: Any]] else { return nil }
        let text = items.compactMap { $0["text"] as? String }.joined()
        guard let open = text.range(of: "<proposed_plan>") else { return nil }
        let afterOpen = text[open.upperBound...]
        guard let close = afterOpen.range(of: "</proposed_plan>") else { return nil }
        let plan = String(afterOpen[..<close.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plan.isEmpty ? nil : plan
    }

    // MARK: - function_call

    private static func functionCallOutput(
        payload: [String: Any], sessionID: SessionID, occurredAt: Date,
        observedAt: Date, evidence: AgentObservationEvidence, currentTurnKey: String?,
        parentTurnKey: String?
    ) -> Output {
        guard let turnKey = currentTurnKey,
              let name = JSONLineParser.nonEmptyString(payload["name"]),
              let callID = JSONLineParser.nonEmptyString(payload["call_id"]) else {
            return Output()
        }
        let arguments = decodedArguments(from: payload)

        // request_user_input → question request (sourceOnly, no route).
        // Register the callID so a later function_call_output can emit question resolved.
        if name == "request_user_input" {
            guard let prompt = buildQuestionPrompt(arguments) else { return Output() }
            let request = UserInputRequestObservation.question(
                QuestionRequestObservation(
                    anchor: .toolActivity(key: callID),
                    responseCapability: .sourceOnly,
                    prompt: prompt
                ))
            return Output(observations: [
                make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                     evidence: evidence,
                     payload: .activity(turnKey: turnKey,
                        observation: .userInput(UserInputActivityObservation(
                            requestKey: callID, kind: .question, update: .requested(request)))))
            ], registeredQuestionCallID: callID)
        }

        // require_escalated expresses intent, not a pending approval. Actual requests
        // arrive through a CLI hook or the desktop IPC pending-request stream.

        // update_plan → full task-list snapshot + ordinary tool activity (trajectory kept).
        if name == "update_plan" {
            var observations: [AgentObservation] = []
            if let todoList = buildTodoListObservation(arguments) {
                observations.append(
                    make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                         evidence: evidence,
                         payload: .turn(turnKey: turnKey, parentTurnKey: parentTurnKey,
                            observation: .todoList(todoList))))
            }
            let operation = operationFrom(name: name, arguments: arguments)
            observations.append(
                make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                     evidence: evidence,
                     payload: .activity(turnKey: turnKey,
                        observation: .tool(ToolActivityObservation(
                            activityKey: callID,
                            update: .started(operation: operation))))))
            return Output(observations: observations)
        }

        // Ordinary tool call → tool started.
        let operation = operationFrom(name: name, arguments: arguments)
        return Output(observations: [
            make(sessionID: sessionID, occurredAt: occurredAt, observedAt: observedAt,
                 evidence: evidence,
                 payload: .activity(turnKey: turnKey,
                    observation: .tool(ToolActivityObservation(
                        activityKey: callID,
                        update: .started(operation: operation)))))
        ])
    }

    private static func operationFrom(name: String, arguments: [String: Any]?) -> AgentOperation {
        if name == "exec_command", let cmd = JSONLineParser.nonEmptyString(arguments?["cmd"]) {
            return .shell(command: cmd)
        }
        let inputSummary = sanitizedSummary(arguments)
        return .tool(name: name, inputSummary: inputSummary)
    }

    private static func sanitizedSummary(_ arguments: [String: Any]?) -> String? {
        guard let arguments, !arguments.isEmpty else { return nil }
        let trimmed = String(describing: arguments).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let limit = 240
        return trimmed.count <= limit ? trimmed : String(trimmed.prefix(limit))
    }

    private static func decodedArguments(from payload: [String: Any]) -> [String: Any]? {
        if let object = payload["arguments"] as? [String: Any] {
            return object
        }
        guard let string = payload["arguments"] as? String,
              let data = string.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    /// Parse `agent_id` (the spawn_agent return value) from the output field of `function_call_output`.
    /// output is a JSON-encoded string, such as `{"agent_id":"...","nickname":"..."}`.
    private static func parseAgentID(from output: Any?) -> String? {
        guard let string = output as? String,
              let data = string.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return JSONLineParser.nonEmptyString(object["agent_id"])
    }

    /// Parse a task-list snapshot from the `update_plan` arguments.
    ///
    /// The `plan` array must exist; an empty array produces empty items (the reducer clears the list accordingly).
    /// Items have no native ID; `step` is the copy text and `status` maps to three states (unknown values treated as pending).
    private static func buildTodoListObservation(_ arguments: [String: Any]?) -> TodoListObservation? {
        guard let arguments,
              let rawPlan = arguments["plan"] as? [[String: Any]] else {
            return nil
        }
        let items = rawPlan.compactMap { raw -> TodoItemObservation? in
            guard let content = sanitizedStep(JSONLineParser.nonEmptyString(raw["step"])) else { return nil }
            let status: TodoItemStatus
            switch raw["status"] as? String {
            case "in_progress": status = .inProgress
            case "completed": status = .completed
            default: status = .pending
            }
            return TodoItemObservation(content: content, status: status)
        }
        let summary = sanitizedStep(JSONLineParser.nonEmptyString(arguments["explanation"]))
        return TodoListObservation(summary: summary, items: items)
    }

    /// Task-list copy redaction: trim and then truncate to a safe length.
    private static func sanitizedStep(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let limit = 240
        return trimmed.count <= limit ? trimmed : String(trimmed.prefix(limit))
    }

    private static func buildQuestionPrompt(_ arguments: [String: Any]?) -> QuestionPromptObservation? {
        guard let arguments,
              let rawQuestions = arguments["questions"] as? [[String: Any]],
              !rawQuestions.isEmpty else {
            return nil
        }
        var items: [QuestionItemObservation] = []
        var seenQuestionKeys = Set<String>()
        for raw in rawQuestions {
            guard let questionKey = JSONLineParser.nonEmptyString(raw["id"]),
                  let text = JSONLineParser.nonEmptyString(raw["question"]),
                  !seenQuestionKeys.contains(questionKey) else {
                continue
            }
            let header = JSONLineParser.nonEmptyString(raw["header"])
            let rawOptions = raw["options"] as? [[String: Any]] ?? []
            let mode: QuestionAnswerModeObservation
            if rawOptions.isEmpty {
                mode = .freeText
            } else {
                var options: [QuestionOptionObservation] = []
                var seenOptionKeys = Set<String>()
                for opt in rawOptions {
                    guard let label = JSONLineParser.nonEmptyString(opt["label"]) else { continue }
                    let optionKey = JSONLineParser.nonEmptyString(opt["id"]) ?? label
                    guard !seenOptionKeys.contains(optionKey) else { continue }
                    seenOptionKeys.insert(optionKey)
                    let description = JSONLineParser.nonEmptyString(opt["description"])
                    options.append(QuestionOptionObservation(
                        optionKey: optionKey, label: label,
                        description: description, allowsFreeform: false))
                }
                guard !options.isEmpty else { continue }
                mode = .singleChoice(options: options)
            }
            seenQuestionKeys.insert(questionKey)
            // QuestionItemObservation validates fields with precondition; non-empty + unique have been ensured above.
            let item = QuestionItemObservation(
                questionKey: questionKey, header: header, text: text, answerMode: mode)
            items.append(item)
        }
        guard !items.isEmpty else { return nil }
        let context = JSONLineParser.nonEmptyString(arguments["context"])
        // QuestionPromptObservation validates non-empty questions + unique questionKey with precondition; ensured.
        return QuestionPromptObservation(context: context, questions: items)
    }

    // MARK: - Helpers

    private static func make(
        sessionID: SessionID, occurredAt: Date, observedAt: Date,
        evidence: AgentObservationEvidence, payload: AgentObservationPayload,
        orderingStream: OrderingStream? = nil
    ) -> AgentObservation {
        AgentObservation(sessionID: sessionID, occurredAt: occurredAt,
                         observedAt: observedAt, evidence: evidence, payload: payload,
                         orderingStream: orderingStream)
    }

    /// Main-turn prompt: keeps the original text (including the harness attachment wrapping, interpreted at display time by the App layer's
    /// `AgentUserPromptDisplay`), applying only a non-empty check.
    private static func sanitizedPrompt(_ value: String?) -> String? {
        guard let value else { return nil }
        return JSONLineParser.nonEmptyString(value)
    }

    private static func parseTimestamp(_ value: Any?) -> Date? {
        guard let string = value as? String else { return nil }
        return try? Date(string, strategy: Date.ISO8601FormatStyle())
    }
}
