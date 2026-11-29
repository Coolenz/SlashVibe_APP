/// Typed observation content already parsed, validated and redacted by Infrastructure.
///
/// Grouped here by the AgentPresence aggregate boundary. Each associated value is still an observation type before entering
/// Application reconciliation, not the Bridge raw payload.
public enum AgentObservationPayload: Sendable, Equatable, Codable {
    case session(SessionObservation)

    /// turnKey is an opaque value that Infrastructure normalizes from the product's native Turn ID.
    /// parentTurnKey nil means a main turn; non-nil means a subagent turn, whose value is the turnKey of the parent turn that spawned it.
    case turn(
        turnKey: String,
        parentTurnKey: String?,
        observation: TurnObservation
    )

    /// Activity uses the same normalized turnKey as its owning Turn.
    /// turnKey routes to a turn (main or subagent) that already exists in the turns map.
    case activity(
        turnKey: String,
        observation: TurnActivityObservation
    )
}
