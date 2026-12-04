/// A lifecycle update reported by a source for the same tool invocation.
public enum ToolActivityUpdate: Sendable, Equatable, Codable {
    /// The tool invocation has started; a repeated started can fill in the operation.
    case started(operation: AgentOperation)

    /// The tool invocation has ended, but the source provided no reliable success / failure conclusion.
    case ended

    /// The source explicitly reports that the tool invocation failed.
    case failed(text: String?)
}
