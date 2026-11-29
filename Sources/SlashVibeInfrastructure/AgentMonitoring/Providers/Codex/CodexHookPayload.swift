import Foundation

/// Typed view of the Codex CLI hook stdin payload.
///
/// Declares only the fields common across events and the event-specific fields the adapter needs; `tool_input` / `tool_response`
/// are kept as `HookJSON` and interpreted by the adapter by `hook_event_name` and `tool_name`.
///
/// Field nullability follows the real fixtures (see `lab/agent-monitoring/fixtures/replay/codex`):
/// - `model` is missing in SessionEnd
/// - `permission_mode` is missing in SessionEnd / PreCompact / PostCompact
/// - `turn_id` is missing in SessionStart / SessionEnd
public struct CodexHookPayload: Sendable, Equatable {
    public let hookEventName: String
    public let sessionID: String
    public let cwd: String?
    public let transcriptPath: String?
    public let model: String?
    public let permissionMode: String?
    public let turnID: String?
    public let agentID: String?
    public let agentType: String?

    public let source: String?
    public let reason: String?

    public let prompt: String?

    public let toolName: String?
    public let toolInput: HookJSON?
    public let toolResponse: HookJSON?
    public let toolUseID: String?

    public let agentTranscriptPath: String?
    public let stopHookActive: Bool?
    public let lastAssistantMessage: String?

    public let trigger: String?
}

extension CodexHookPayload: Codable {
    enum CodingKeys: String, CodingKey {
        case hookEventName = "hook_event_name"
        case sessionID = "session_id"
        case cwd
        case transcriptPath = "transcript_path"
        case model
        case permissionMode = "permission_mode"
        case turnID = "turn_id"
        case agentID = "agent_id"
        case agentType = "agent_type"

        case source
        case reason

        case prompt

        case toolName = "tool_name"
        case toolInput = "tool_input"
        case toolResponse = "tool_response"
        case toolUseID = "tool_use_id"

        case agentTranscriptPath = "agent_transcript_path"
        case stopHookActive = "stop_hook_active"
        case lastAssistantMessage = "last_assistant_message"

        case trigger
    }
}

enum CodexHookPayloadParser {
    static func decode(_ data: Data) throws -> CodexHookPayload {
        try JSONDecoder().decode(CodexHookPayload.self, from: data)
    }
}
