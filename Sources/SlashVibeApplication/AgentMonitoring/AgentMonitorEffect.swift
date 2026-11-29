import SlashVibeDomain

/// Side-effect descriptions handed to the outer layer for execution after Agent Monitor Application completes one state reduction.
///
/// An Effect only stores the data needed for execution, contains no closures, and is not executed directly inside a reducer.
public enum AgentMonitorEffect: Sendable, Equatable {
    /// Close response channels that are no longer awaited; an empty set should not produce an Effect.
    case drainResponseRoutes(requestIDs: Set<UserInputID>)

    /// Create or update the completion card of the same Turn; the Presence must contain a terminal Turn.
    case upsertCompletion(presence: AgentPresence)

    /// Remove the corresponding completion card when a new Turn starts or the session terminates.
    case removeCompletion(turnID: TurnID)
}
