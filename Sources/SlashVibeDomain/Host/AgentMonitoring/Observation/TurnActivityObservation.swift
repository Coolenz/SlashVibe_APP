/// A source observation of one activity within an already-normalized turn.
///
/// The owning turnKey is provided by AgentObservationPayload.activity. Application combines the TurnID,
/// Activity kind and local key to construct a TurnActivity that can be written to TurnActivityLog.
///
/// Subagent lifecycle is not here — under direction A a subagent is an independent turn, whose start/stop/progress
/// go through AgentObservationPayload.turn, and whose internal tool calls go through .activity(.tool).
public enum TurnActivityObservation: Sendable, Equatable, Codable {
    case tool(ToolActivityObservation)
    case userInput(UserInputActivityObservation)
}
