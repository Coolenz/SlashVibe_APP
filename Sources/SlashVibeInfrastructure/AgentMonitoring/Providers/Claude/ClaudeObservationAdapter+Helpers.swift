import Foundation
import SlashVibeDomain

/// Decoding entry of `ClaudeHookPayload`. The Claude hook payload contains no Date fields,
/// so the default `JSONDecoder` is used; tool_input / tool_response keep their structure via `HookJSON`.
enum ClaudeHookPayloadParser {
    static func decode(_ data: Data) throws -> ClaudeHookPayload {
        try JSONDecoder().decode(ClaudeHookPayload.self, from: data)
    }
}

/// Derive a `JumpAnchor` from the hook invocation context.
///
/// When Claude Code runs in a terminal the anchor is a terminal target, reusing the shared `TerminalContextAnchor`;
/// when running in Claude Desktop (`com.anthropic.claudefordesktop`) the anchor is a session-level
/// GUI target — `claudeDesktopSession(sessionID: cliSessionId)`, which the executor looks up in the
/// GUI store before firing and resolves to the GUI `sessionId` (same shape as Codex's `CodexContextAnchor` routing
/// by bundle id).
enum ClaudeContextAnchor {
    static let claudeDesktopBundleIdentifier = "com.anthropic.claudefordesktop"

    static func jumpAnchor(from context: HookInvocationContext, sessionID: String) -> JumpAnchor? {
        if context.bundleIdentifier == claudeDesktopBundleIdentifier {
            return .application(.claudeDesktopSession(sessionID: sessionID))
        }
        return TerminalContextAnchor.jumpAnchor(from: context)
    }
}

/// Derive an `AgentOperation` from `tool_name` + `tool_input`.
///
/// Bash takes `command`; AskUserQuestion produces no reviewable shell/tool operation summary;
/// other tools take one main input field as a redacted summary. When unparseable, returns nil and the adapter rejects the frame.
enum ClaudeToolOperation {
    static func operation(toolName: String, toolInput: HookJSON?) -> AgentOperation? {
        switch toolName {
        case "Bash":
            guard let command = ClaudeObservationAdapter.sanitized(toolInput?.value(forKey: "command")?.string) else {
                return nil
            }
            return .shell(command: command)
        case "AskUserQuestion":
            return .tool(name: toolName, inputSummary: nil)
        default:
            return .tool(name: toolName, inputSummary: summarize(toolInput))
        }
    }

    private static func summarize(_ input: HookJSON?) -> String? {
        guard let object = input?.object else { return nil }
        for key in ["file_path", "command", "pattern", "url", "description", "query", "prompt"] {
            if let value = ClaudeObservationAdapter.sanitized(object[key]?.string) {
                return value
            }
        }
        return nil
    }
}

/// Parse the `tool_input.questions` of AskUserQuestion into `QuestionPromptObservation`.
///
/// questionKey = question text (the provider's own answers are keyed by text);
/// optionKey = option label (provider answers use the label as the value).
/// Claude's "Other" freeform is a UI capability and not in the options array, so allowsFreeform is always false.
enum ClaudeQuestionPrompt {
    static func prompt(from toolInput: HookJSON?) -> QuestionPromptObservation? {
        guard let questions = toolInput?.value(forKey: "questions")?.array else {
            return nil
        }
        let items = questions.compactMap { question -> QuestionItemObservation? in
            guard let text = ClaudeObservationAdapter.sanitized(question.value(forKey: "question")?.string) else {
                return nil
            }
            let header = ClaudeObservationAdapter.sanitized(question.value(forKey: "header")?.string)
            let multiSelect = question.value(forKey: "multiSelect")?.bool ?? false
            let optionsArray = question.value(forKey: "options")?.array ?? []
            let options = optionsArray.compactMap { option -> QuestionOptionObservation? in
                guard let label = ClaudeObservationAdapter.sanitized(option.value(forKey: "label")?.string) else {
                    return nil
                }
                return QuestionOptionObservation(
                    optionKey: label,
                    label: label,
                    description: ClaudeObservationAdapter.sanitized(option.value(forKey: "description")?.string),
                    allowsFreeform: false
                )
            }
            let mode: QuestionAnswerModeObservation
            if options.isEmpty {
                mode = .freeText
            } else if multiSelect {
                mode = .multipleChoice(options: options)
            } else {
                mode = .singleChoice(options: options)
            }
            return QuestionItemObservation(questionKey: text, header: header, text: text, answerMode: mode)
        }
        guard !items.isEmpty else {
            return nil
        }
        return QuestionPromptObservation(context: nil, questions: items)
    }
}

/// Parse a normal tool's PermissionRequest into `ApprovalPrompt`.
///
/// operation shares the same derivation logic as PreToolUse, ensuring what the user reviews matches the operation about to run.
/// Claude PermissionRequest carries no reason field (permission_suggestions are capability suggestions, not reasons).
enum ClaudeApprovalPrompt {
    static func prompt(toolName: String, toolInput: HookJSON?) -> ApprovalPrompt? {
        guard let operation = ClaudeToolOperation.operation(toolName: toolName, toolInput: toolInput) else {
            return nil
        }
        return ApprovalPrompt(operation: operation, reason: nil)
    }
}

/// The four response options of Claude `ExitPlanMode` (SlashVibe catalog, not extracted
/// from hook events — the event has no such options; the copy uses its own style and does not mirror the provider verbatim — the native options 1/2
/// copy itself has four context variants, see design/agents/claude.md "Plan approval"). `key` corresponds to the `RelayResponseSerializer`
/// mapping: auto → allow+setMode(auto), manual → allow+setMode(default),
/// revise → deny + user feedback, reject → deny+interrupt (= GUI reject / CLI ESC).
enum ClaudePlanApprovalOptions {
    static let writeBackOptions: [PlanApprovalResponseOption] = [
        .init(key: "auto", title: "Auto mode"),
        .init(key: "manual", title: "Manual approval"),
        .init(key: "revise", title: "Tell Claude what to change", allowsFeedback: true),
        .init(key: "reject", title: "Reject"),
    ]
}
