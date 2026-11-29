import Foundation
import SlashVibeDomain

/// Derive an `AgentOperation` from `tool_name` + `tool_input` (Codex version).
///
/// `Bash` takes `tool_input.command`; other tools take one main input field as a redacted summary,
/// string values are returned directly and array values take the first string element (covering the `targets` of
/// `multi_agent_v1wait_agent`). When unparseable, returns nil and the adapter rejects the frame.
enum CodexToolOperation {
    static func operation(toolName: String, toolInput: HookJSON?) -> AgentOperation? {
        switch toolName {
        case "Bash":
            guard let command = HookText.sanitized(toolInput?.value(forKey: "command")?.string) else {
                return nil
            }
            return .shell(command: command)
        default:
            return .tool(name: toolName, inputSummary: summarize(toolInput))
        }
    }

    private static func summarize(_ input: HookJSON?) -> String? {
        guard let object = input?.object else { return nil }
        for key in ["command", "message", "target", "targets", "file_path", "pattern", "url", "description", "query", "prompt"] {
            if let value = object[key] {
                if let string = HookText.sanitized(value.string) {
                    return string
                }
                if let first = value.array?.first(where: { $0.string != nil }), let string = HookText.sanitized(first.string) {
                    return string
                }
            }
        }
        return nil
    }
}
