/// A structured operation the Agent is about to perform or has performed.
///
/// AgentOperation only describes "what to do" and does not express whether the operation needs approval,
/// whether it has started, or its final execution result.
/// All associated text must be redacted and checked non-empty before entering Domain.
public enum AgentOperation: Sendable, Equatable, Codable {
    /// Run a shell command; command keeps the full command content the user needs to review.
    case shell(command: String)

    /// Call an arbitrary Agent / MCP tool; inputSummary is the redacted input summary.
    case tool(name: String, inputSummary: String?)

    /// Call a tool of an MCP server (the elicitation tool-approval form); server / tool are kept separately
    /// to preserve ownership, and inputSummary is the redacted parameter summary (tool_params_display).
    case mcpTool(server: String, tool: String, inputSummary: String?)

    /// When the source schema itself provides only a natural-language operation, keep its non-empty readable description.
    ///
    /// When a known structure fails to parse, lacks a required field, or is empty after redaction, the observation must be rejected,
    /// and this case must not be used to mask an adapter contract bug.
    case described(String)
}
