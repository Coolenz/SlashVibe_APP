/// The kind of structured activity the Agent performs within one turn.
public enum TurnActivityKind: Hashable, Sendable {
    /// An ordinary tool or shell operation.
    case tool

    /// One subagent lifecycle.
    case subagent

    /// An interaction waiting for the user to approve or answer.
    case userInput(UserInputKind)
}
