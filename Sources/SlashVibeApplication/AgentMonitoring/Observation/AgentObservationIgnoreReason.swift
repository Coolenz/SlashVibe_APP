/// Reasons the reducer normally ignores an observation.
///
/// These cases come from duplicates, late arrivals, or the product constraint of currently keeping only the most recent Turn, and are not data errors.
public enum AgentObservationIgnoreReason: Sendable, Equatable {
    /// The observation brought no new content.
    case duplicate

    /// The observation's business time is earlier than the already accepted state.
    case stale

    /// The observation belongs to a Turn that is no longer retained.
    case turnNotCurrent

    /// The observation tries to create a new Activity or UserInput in a terminal Turn.
    case turnAlreadyTerminal

    /// The current scenario can no longer wait for started, and only an activity terminal that cannot be reduced was received.
    case activityStartMissing
}
