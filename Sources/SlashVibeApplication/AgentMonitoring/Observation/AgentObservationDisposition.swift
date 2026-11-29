/// The reducer's disposition conclusion for one observation.
public enum AgentObservationDisposition: Sendable, Equatable {
    /// The observation has been accepted; the Registry may be updated and Effects produced.
    case applied

    /// The observation is an expected duplicate, a late arrival, or state that is no longer retained.
    case ignored(AgentObservationIgnoreReason)

    /// The observation's content or business identity contradict each other.
    case rejected(AgentObservationRejection)
}
