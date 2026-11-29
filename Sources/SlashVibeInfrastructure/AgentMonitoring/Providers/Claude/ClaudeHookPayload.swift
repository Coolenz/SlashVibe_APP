import Foundation

/// Typed view of the Claude Code CLI hook stdin payload.
///
/// Declares only the fields common across events and the event-specific fields the adapter needs; `tool_input` / `tool_response`
/// are kept as `HookJSON` and interpreted by the adapter by `hook_event_name` and `tool_name`.
public struct ClaudeHookPayload: Sendable, Equatable {
    public let hookEventName: String
    public let sessionID: String
    public let promptID: String?
    public let cwd: String?
    public let transcriptPath: String?
    public let permissionMode: String?
    public let agentID: String?
    public let agentType: String?

    public let source: String?
    public let sessionTitle: String?

    public let prompt: String?

    public let toolName: String?
    public let toolInput: HookJSON?
    public let toolResponse: HookJSON?
    public let toolUseID: String?
    public let durationMs: Int?

    public let permissionSuggestions: HookJSON?

    public let error: String?
    public let isInterrupt: Bool?

    public let stopHookActive: Bool?
    public let lastAssistantMessage: String?
    public let agentTranscriptPath: String?

    public let reason: String?

    public let mcpServerName: String?
    public let mode: String?
    public let elicitationID: String?
    public let action: String?
}

extension ClaudeHookPayload: Codable {
    enum CodingKeys: String, CodingKey {
        case hookEventName = "hook_event_name"
        case sessionID = "session_id"
        case promptID = "prompt_id"
        case cwd
        case transcriptPath = "transcript_path"
        case permissionMode = "permission_mode"
        case agentID = "agent_id"
        case agentType = "agent_type"

        case source
        case sessionTitle = "session_title"

        case prompt

        case toolName = "tool_name"
        case toolInput = "tool_input"
        case toolResponse = "tool_response"
        case toolUseID = "tool_use_id"
        case durationMs = "duration_ms"

        case permissionSuggestions = "permission_suggestions"

        case error
        case isInterrupt = "is_interrupt"

        case stopHookActive = "stop_hook_active"
        case lastAssistantMessage = "last_assistant_message"
        case agentTranscriptPath = "agent_transcript_path"

        case reason
        case mcpServerName = "mcp_server_name"
        case mode
        case elicitationID = "elicitation_id"
        case action
    }
}
