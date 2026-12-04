/// The external evidence category on which an AgentObservation is based.
///
/// This type serves only Application ingestion / reconciliation and does not enter Presence.
/// The concrete adapters, file paths, sockets and connection identities remain privately held by Infrastructure.
public enum AgentObservationEvidence: Sendable, Equatable, Codable {
    /// The Agent provides it directly through an event interface, e.g. hook or bridge.
    case directEvent

    /// Rebuilt from product persistent records such as transcript and rollout.
    case persistedRecord
}
