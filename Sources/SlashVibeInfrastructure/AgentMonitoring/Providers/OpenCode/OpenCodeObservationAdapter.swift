import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Stateless parser from OpenCode server plugin events → typed `AgentObservation` (hook integration chain).
///
/// Cross-frame information (turn key, tool name,
/// parent session ownership, prompt and completion copy) is carried by plugin-filled fields, and the adapter does not cache across frames. A missing required field or
/// an unknown event name rejects the whole frame, recording only the frameID and not the raw data.
///
/// A subagent is a child session with `parentID` (same file, "7. Subagents"): frames of a child session attach to the parent session —
/// a child-session turn is a sub-turn of the parent session's current turn, tools and approvals inside a child session belong to the parent session's current turn,
/// and the child session itself creates no card.
///
/// source policy: `permission.asked` is delivered by the plugin as blocking → `.writeBack`, the rest are fire-and-forget.
public enum OpenCodeObservationAdapter: HookObservationAdapter {
    public static func observations(
        frameID: String,
        payload: Data,
        context: HookInvocationContext,
        deliveryMode: DeliveryMode,
        observedAt: Date
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        let decoded: OpenCodeHookPayload
        do {
            decoded = try OpenCodeHookPayloadParser.decode(payload)
        } catch {
            return .failure(HookAdapterRejection(frameID: frameID, reason: "undecodable payload: \(error)"))
        }
        let frame = Frame(
            frameID: frameID,
            payload: decoded,
            occurredAt: Date(timeIntervalSince1970: decoded.created / 1_000),
            observedAt: observedAt,
            deliveryMode: deliveryMode
        )

        switch decoded.type {
        case "session.created":
            return sessionCreated(frame)
        case "session.renamed", "session.moved":
            return sessionDescriptor(frame)
        case "session.archived", "session.deleted":
            return sessionEnded(frame)
        case "session.unarchived":
            // Un-archiving does not restore the card; the session naturally returns to the island on its next turn activity.
            return .success([])
        case "session.execution.started":
            return turnStarted(frame)
        case "session.execution.succeeded", "session.execution.failed", "session.execution.interrupted":
            return turnEnded(frame)
        case "session.tool.called":
            return toolCalled(frame)
        case "session.tool.success", "session.tool.failed":
            return toolEnded(frame)
        case "permission.asked":
            return permissionAsked(frame)
        case "permission.replied":
            return permissionReplied(frame)
        case "form.created":
            return formCreated(frame)
        case "form.replied", "form.cancelled":
            return formEnded(frame)
        default:
            return .failure(frame.reject("unknown event type: \(decoded.type)"))
        }
    }

    // MARK: - Session

    private static func sessionCreated(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let sessionID = frame.dataString("sessionID") else {
            return .failure(frame.reject("session.created missing sessionID"))
        }
        // Child sessions create no cards: their turns attach to the parent session via execution.* frames.
        if frame.data.value(forKey: "parentID")?.string != nil {
            return .success([])
        }
        let id = SessionID(product: .openCode, productSessionID: sessionID)
        var observations = [frame.observation(id, .session(.started))]
        let title = sanitized(frame.dataString("title"))
        let directory = sanitized(frame.data.value(forKey: "location")?.value(forKey: "directory")?.string)
            ?? sanitized(frame.payload.cwd)
        if title != nil || directory != nil {
            observations.append(frame.observation(id, .session(.descriptor(
                SessionDescriptorObservation(title: title, workingDirectory: directory)
            ))))
        }
        return .success(observations)
    }

    private static func sessionDescriptor(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let sessionID = frame.dataString("sessionID") else {
            return .failure(frame.reject("\(frame.payload.type) missing sessionID"))
        }
        guard frame.supplement?.parentSessionID == nil else { return .success([]) }
        let id = SessionID(product: .openCode, productSessionID: sessionID)
        let title = frame.payload.type == "session.renamed" ? sanitized(frame.dataString("title")) : nil
        let directory = sanitized(frame.data.value(forKey: "location")?.value(forKey: "directory")?.string)
            ?? sanitized(frame.payload.cwd)
        guard title != nil || directory != nil else {
            return .failure(frame.reject("\(frame.payload.type) carries neither title nor directory"))
        }
        return .success([frame.observation(id, .session(.descriptor(
            SessionDescriptorObservation(title: title, workingDirectory: directory)
        )))])
    }

    private static func sessionEnded(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let sessionID = frame.dataString("sessionID") else {
            return .failure(frame.reject("\(frame.payload.type) missing sessionID"))
        }
        guard frame.supplement?.parentSessionID == nil else { return .success([]) }
        let id = SessionID(product: .openCode, productSessionID: sessionID)
        return .success([frame.observation(id, .session(.ended))])
    }

    // MARK: - Turn

    /// Turn key = the `created` (milliseconds) of `execution.started`: it equals `session_v2.time_busy` millisecond for millisecond
    /// (sampling conclusion 1), so the read layer and live frames line up on the same turn.
    private static func turnStarted(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let sessionID = frame.dataString("sessionID") else {
            return .failure(frame.reject("session.execution.started missing sessionID"))
        }
        let ownTurnKey = turnKey(created: frame.payload.created)
        let start = TurnStartObservation(taskPrompt: sanitized(frame.supplement?.promptText))
        switch frame.ownership(sessionID: sessionID) {
        case .main(let id):
            return .success([frame.observation(id, .turn(
                turnKey: ownTurnKey, parentTurnKey: nil, observation: .started(start)
            ))])
        case .subagent(let parentID, let parentTurnKey):
            return .success([frame.observation(parentID, .turn(
                turnKey: subagentTurnKey(sessionID: sessionID, turnKey: ownTurnKey),
                parentTurnKey: parentTurnKey,
                observation: .started(TurnStartObservation(taskPrompt: start.taskPrompt, role: "subagent"))
            ))])
        case .unattributed(let reason):
            return .failure(frame.reject(reason))
        }
    }

    private static func turnEnded(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let sessionID = frame.dataString("sessionID") else {
            return .failure(frame.reject("\(frame.payload.type) missing sessionID"))
        }
        guard let ownTurnKey = sanitized(frame.supplement?.turnKey) else {
            return .failure(frame.reject("\(frame.payload.type) missing slashvibe.turnKey"))
        }
        let completion = TurnCompletionObservation(text: sanitized(frame.supplement?.lastText))
        let outcome: TurnObservation
        switch frame.payload.type {
        case "session.execution.succeeded": outcome = .completed(completion)
        case "session.execution.failed": outcome = .failed(completion)
        default: outcome = .aborted(completion)
        }
        switch frame.ownership(sessionID: sessionID) {
        case .main(let id):
            return .success([frame.observation(id, .turn(
                turnKey: ownTurnKey, parentTurnKey: nil, observation: outcome
            ))])
        case .subagent(let parentID, let parentTurnKey):
            return .success([frame.observation(parentID, .turn(
                turnKey: subagentTurnKey(sessionID: sessionID, turnKey: ownTurnKey),
                parentTurnKey: parentTurnKey,
                observation: outcome
            ))])
        case .unattributed(let reason):
            return .failure(frame.reject(reason))
        }
    }

    // MARK: - Tool activity

    private static func toolCalled(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let (id, turnKey) = frame.activityOwner() else {
            return .failure(frame.reject("session.tool.called unattributed: missing sessionID or slashvibe turn keys"))
        }
        guard let activityKey = frame.dataString("id") else {
            return .failure(frame.reject("session.tool.called missing id"))
        }
        guard let toolName = sanitized(frame.supplement?.toolName) else {
            return .failure(frame.reject("session.tool.called missing slashvibe.toolName"))
        }
        guard let operation = OpenCodeToolOperation.operation(toolName: toolName, input: frame.data.value(forKey: "input")) else {
            return .failure(frame.reject("session.tool.called unresolved operation for tool=\(toolName)"))
        }
        return .success([frame.observation(id, .activity(
            turnKey: turnKey,
            observation: .tool(ToolActivityObservation(activityKey: activityKey, update: .started(operation: operation)))
        ))])
    }

    private static func toolEnded(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let (id, turnKey) = frame.activityOwner() else {
            return .failure(frame.reject("\(frame.payload.type) unattributed: missing sessionID or slashvibe turn keys"))
        }
        guard let activityKey = frame.dataString("id") else {
            return .failure(frame.reject("\(frame.payload.type) missing id"))
        }
        let update: ToolActivityUpdate
        if frame.payload.type == "session.tool.failed" {
            let error = frame.data.value(forKey: "error")
            let text = sanitized(error?.value(forKey: "message")?.string) ?? sanitized(error?.string) ?? "Tool failed"
            update = .failed(text: text)
        } else {
            update = .ended
        }
        var observations = [frame.observation(id, .activity(
            turnKey: turnKey,
            observation: .tool(ToolActivityObservation(activityKey: activityKey, update: update))
        ))]
        // The todo list is carried by the result metadata of todowrite.
        if frame.payload.type == "session.tool.success",
           frame.supplement?.toolName == "todowrite",
           let todos = OpenCodeTodoList.observation(from: frame.data.value(forKey: "metadata")?.value(forKey: "todos")) {
            observations.append(frame.observation(id, .turn(
                turnKey: turnKey, parentTurnKey: nil, observation: .todoList(todos)
            )))
        }
        return .success(observations)
    }

    // MARK: - Approval

    /// An approval request directly carries the tool call id (`source.id`, sampling conclusion 3) and is correlated by id, with no cross-frame pairing needed.
    /// The request key uses OpenCode's request id (`per_…`): `permission.replied` carries only `requestID`.
    private static func permissionAsked(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let (id, turnKey) = frame.activityOwner() else {
            return .failure(frame.reject("permission.asked unattributed: missing sessionID or slashvibe turn keys"))
        }
        guard let requestID = frame.dataString("id") else {
            return .failure(frame.reject("permission.asked missing id"))
        }
        guard let action = frame.dataString("action") else {
            return .failure(frame.reject("permission.asked missing action"))
        }
        let resources = (frame.data.value(forKey: "resources")?.array ?? []).compactMap { sanitized($0.string) }
        let operation: AgentOperation
        if action == OpenCodeToolOperation.shellToolName {
            guard !resources.isEmpty else {
                return .failure(frame.reject("permission.asked shell without resources"))
            }
            operation = .shell(command: resources.joined(separator: "; "))
        } else {
            operation = .tool(name: action, inputSummary: resources.first)
        }
        let toolActivityKey = frame.data.value(forKey: "source")?.value(forKey: "id")?.string ?? requestID
        let capability: UserInputResponseCapability = frame.deliveryMode == .blocking ? .writeBack : .sourceOnly
        let request = ApprovalRequestObservation(
            toolActivityKey: toolActivityKey,
            responseCapability: capability,
            prompt: ApprovalPrompt(operation: operation, reason: sanitized(frame.dataString("message"))),
            requestKey: requestID
        )
        return .success([frame.observation(id, .activity(
            turnKey: turnKey,
            observation: .userInput(UserInputActivityObservation(
                requestKey: requestID, kind: .approval, update: .requested(.approval(request))
            ))
        ))])
    }

    /// Answering in any client emits `permission.replied`; `reject` also ends all pending
    /// requests of the same session, each emitting once (sampling conclusion 5).
    private static func permissionReplied(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let (id, turnKey) = frame.activityOwner() else {
            return .failure(frame.reject("permission.replied unattributed: missing sessionID or slashvibe turn keys"))
        }
        guard let requestID = frame.dataString("requestID") else {
            return .failure(frame.reject("permission.replied missing requestID"))
        }
        let decision: ApprovalDecision
        switch frame.dataString("reply") {
        case "once", "always": decision = .approve
        case "reject": decision = .deny
        default: return .failure(frame.reject("permission.replied missing or unknown reply"))
        }
        return .success([frame.observation(id, .activity(
            turnKey: turnKey,
            observation: .userInput(UserInputActivityObservation(
                requestKey: requestID, kind: .approval, update: .resolved(.approval(decision))
            ))
        ))])
    }

    // MARK: - Question (read-only: shown on the card + jump back to answer)

    private static func formCreated(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let form = frame.data.value(forKey: "form"),
              let formID = sanitized(form.value(forKey: "id")?.string),
              let sessionID = sanitized(form.value(forKey: "sessionID")?.string) else {
            return .failure(frame.reject("form.created missing form id or sessionID"))
        }
        // The form of an MCP elicitation has no session ownership.
        if sessionID == globalFormSessionID { return .success([]) }
        guard let (id, turnKey) = frame.activityOwner(sessionID: sessionID) else {
            return .failure(frame.reject("form.created unattributed: missing slashvibe turn keys"))
        }
        guard let prompt = OpenCodeQuestionPrompt.prompt(fields: form.value(forKey: "fields")) else {
            return .failure(frame.reject("form.created without usable fields"))
        }
        let request = QuestionRequestObservation(
            anchor: .toolActivity(key: formID),
            responseCapability: .sourceOnly,
            prompt: prompt
        )
        return .success([frame.observation(id, .activity(
            turnKey: turnKey,
            observation: .userInput(UserInputActivityObservation(
                requestKey: formID, kind: .question, update: .requested(.question(request))
            ))
        ))])
    }

    private static func formEnded(_ frame: Frame) -> Result<[AgentObservation], HookAdapterRejection> {
        guard let formID = frame.dataString("id"), let sessionID = frame.dataString("sessionID") else {
            return .failure(frame.reject("\(frame.payload.type) missing id or sessionID"))
        }
        if sessionID == globalFormSessionID { return .success([]) }
        guard let (id, turnKey) = frame.activityOwner(sessionID: sessionID) else {
            return .failure(frame.reject("\(frame.payload.type) unattributed: missing slashvibe turn keys"))
        }
        let resolution: UserInputResolutionObservation =
            frame.payload.type == "form.replied" ? .questionAnswered : .resolvedAtSource
        return .success([frame.observation(id, .activity(
            turnKey: turnKey,
            observation: .userInput(UserInputActivityObservation(
                requestKey: formID, kind: .question, update: .resolved(resolution)
            ))
        ))])
    }

    // MARK: - Helpers

    static let globalFormSessionID = "global"

    static func turnKey(created: Double) -> String {
        String(Int64(created))
    }

    /// Key of a child-session turn: unique under the parent session (child session id prefix), so multiple turns of the same child session do not conflict.
    static func subagentTurnKey(sessionID: String, turnKey: String) -> String {
        "\(sessionID):\(turnKey)"
    }

    static func sanitized(_ value: String?, max: Int = 1_200) -> String? {
        HookText.sanitized(value, max: max)
    }

    /// Parse context of one frame: time, filled fields and session-ownership judgment are centralized here, and each event branch only takes fields.
    private struct Frame {
        let frameID: String
        let payload: OpenCodeHookPayload
        let occurredAt: Date
        let observedAt: Date
        let deliveryMode: DeliveryMode

        enum Ownership {
            case main(SessionID)
            case subagent(parent: SessionID, parentTurnKey: String)
            case unattributed(String)
        }

        var data: HookJSON { payload.data }
        var supplement: OpenCodeHookPayload.Supplement? { payload.slashvibe }

        func dataString(_ key: String) -> String? {
            OpenCodeObservationAdapter.sanitized(data.value(forKey: key)?.string)
        }

        func reject(_ reason: String) -> HookAdapterRejection {
            HookAdapterRejection(frameID: frameID, reason: reason)
        }

        func ownership(sessionID: String) -> Ownership {
            guard let parent = OpenCodeObservationAdapter.sanitized(supplement?.parentSessionID) else {
                return .main(SessionID(product: .openCode, productSessionID: sessionID))
            }
            guard let parentTurnKey = OpenCodeObservationAdapter.sanitized(supplement?.parentTurnKey) else {
                return .unattributed("\(payload.type) from subagent session missing slashvibe.parentTurnKey")
            }
            return .subagent(
                parent: SessionID(product: .openCode, productSessionID: parent),
                parentTurnKey: parentTurnKey
            )
        }

        /// Ownership of activities (tools, approvals, questions): main session → this session's current turn; child session → parent session's current turn.
        func activityOwner(sessionID explicit: String? = nil) -> (SessionID, String)? {
            guard let sessionID = explicit ?? dataString("sessionID") else { return nil }
            switch ownership(sessionID: sessionID) {
            case .main(let id):
                guard let turnKey = OpenCodeObservationAdapter.sanitized(supplement?.turnKey) else { return nil }
                return (id, turnKey)
            case .subagent(let parent, let parentTurnKey):
                return (parent, parentTurnKey)
            case .unattributed:
                return nil
            }
        }

        func observation(_ id: SessionID, _ payload: AgentObservationPayload) -> AgentObservation {
            AgentObservation(
                sessionID: id,
                occurredAt: occurredAt,
                observedAt: observedAt,
                evidence: .directEvent,
                payload: payload
            )
        }
    }
}

/// OpenCode tool input → `AgentOperation`: shell takes `command`, other tools take one main input field as the summary.
enum OpenCodeToolOperation {
    static let shellToolName = "shell"

    static func operation(toolName: String, input: HookJSON?) -> AgentOperation? {
        if toolName == shellToolName {
            guard let command = OpenCodeObservationAdapter.sanitized(input?.value(forKey: "command")?.string) else {
                return nil
            }
            return .shell(command: command)
        }
        return .tool(name: toolName, inputSummary: summarize(input))
    }

    private static func summarize(_ input: HookJSON?) -> String? {
        guard let object = input?.object else { return nil }
        for key in ["filePath", "path", "command", "pattern", "url", "description", "query", "prompt"] {
            if let value = OpenCodeObservationAdapter.sanitized(object[key]?.string) {
                return value
            }
        }
        return nil
    }
}

/// `fields` of `form.created` → `QuestionPromptObservation`:
/// `key` is `q0`…; `type` is `string` (single choice) or `multiselect`; option value and label are the same.
/// `custom: true` (free input allowed) is not included in the observation: v1 questions are read-only, and answering is done inside OpenCode.
enum OpenCodeQuestionPrompt {
    static func prompt(fields: HookJSON?) -> QuestionPromptObservation? {
        let items = (fields?.array ?? []).compactMap { field -> QuestionItemObservation? in
            guard let key = OpenCodeObservationAdapter.sanitized(field.value(forKey: "key")?.string),
                  let text = OpenCodeObservationAdapter.sanitized(field.value(forKey: "description")?.string)
                    ?? OpenCodeObservationAdapter.sanitized(field.value(forKey: "title")?.string) else {
                return nil
            }
            let options = (field.value(forKey: "options")?.array ?? []).compactMap { option -> QuestionOptionObservation? in
                guard let value = OpenCodeObservationAdapter.sanitized(option.value(forKey: "value")?.string) else {
                    return nil
                }
                return QuestionOptionObservation(
                    optionKey: value,
                    label: OpenCodeObservationAdapter.sanitized(option.value(forKey: "label")?.string) ?? value,
                    description: OpenCodeObservationAdapter.sanitized(option.value(forKey: "description")?.string)
                )
            }
            let mode: QuestionAnswerModeObservation
            if options.isEmpty {
                mode = .freeText
            } else if field.value(forKey: "type")?.string == "multiselect" {
                mode = .multipleChoice(options: options)
            } else {
                mode = .singleChoice(options: options)
            }
            return QuestionItemObservation(
                questionKey: key,
                header: OpenCodeObservationAdapter.sanitized(field.value(forKey: "title")?.string),
                text: text,
                answerMode: mode
            )
        }
        return items.isEmpty ? nil : QuestionPromptObservation(questions: items)
    }
}

/// `todos` of the todowrite result metadata → `TodoListObservation`; an item with an unknown status is skipped whole.
enum OpenCodeTodoList {
    static func observation(from todos: HookJSON?) -> TodoListObservation? {
        guard let array = todos?.array else { return nil }
        let items = array.compactMap { todo -> TodoItemObservation? in
            guard let content = OpenCodeObservationAdapter.sanitized(todo.value(forKey: "content")?.string) else {
                return nil
            }
            let status: TodoItemStatus
            switch todo.value(forKey: "status")?.string {
            case "pending": status = .pending
            case "in_progress": status = .inProgress
            case "completed": status = .completed
            default: return nil
            }
            return TodoItemObservation(content: content, status: status)
        }
        return TodoListObservation(summary: nil, items: items)
    }
}
