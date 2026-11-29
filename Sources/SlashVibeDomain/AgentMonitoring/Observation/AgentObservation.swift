import Foundation

/// A typed observation that Infrastructure hands to Application ingestion / reconciliation.
///
/// An AgentObservation may still be duplicated, late, out of order or incomplete. Application
/// uses the Session, Turn and Activity keys already normalized by Infrastructure to construct the complete
/// Domain IDs, then reduces directly into Presence.
public struct AgentObservation: Sendable, Equatable, Codable {
    /// The normalized product session identity; different sources of the same session must produce the same SessionID.
    public let sessionID: SessionID

    /// The best known time the external fact occurred.
    ///
    /// When the source has no fact time, Infrastructure explicitly uses observedAt, rather than
    /// letting Application or Domain call Date() during reduction.
    public let occurredAt: Date

    /// The time SlashVibe received or discovered this observation.
    public let observedAt: Date

    /// The evidence category the observation is based on, used only by ingestion / reconciliation.
    public let evidence: AgentObservationEvidence

    /// Parsed, validated and redacted typed content; not the Bridge raw payload.
    public let payload: AgentObservationPayload

    /// Ordering-stream tag; default nil = compared with the whole-session clock.
    public let orderingStream: OrderingStream?

    /// The agent process that executed this turn (the direct parent of the relay in the hook frame's ancestry chain = the process that launched the frame;
    /// design/perception.md "A2.4 Zombie-turn check"). nil = no record (ancestry unavailable
    /// or a non-hook source), and death verdicts do not apply to turns with no record. A runtime fact, not part of Codable
    /// (replay batches have no such record, same as the "replay batches carry no credentials" principle).
    public let executor: AncestorProcess?

    public init(
        sessionID: SessionID,
        occurredAt: Date,
        observedAt: Date,
        evidence: AgentObservationEvidence,
        payload: AgentObservationPayload,
        orderingStream: OrderingStream? = nil,
        executor: AncestorProcess? = nil
    ) {
        self.sessionID = sessionID
        self.occurredAt = occurredAt
        self.observedAt = observedAt
        self.evidence = evidence
        self.payload = payload
        self.orderingStream = orderingStream
        self.executor = executor
    }

    /// A copy that keeps all fields and adds the executor (used by ingress).
    public func withExecutor(_ executor: AncestorProcess) -> AgentObservation {
        AgentObservation(
            sessionID: sessionID,
            occurredAt: occurredAt,
            observedAt: observedAt,
            evidence: evidence,
            payload: payload,
            orderingStream: orderingStream,
            executor: executor
        )
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID, occurredAt, observedAt, evidence, payload, orderingStream
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        occurredAt = try container.decode(Date.self, forKey: .occurredAt)
        observedAt = try container.decode(Date.self, forKey: .observedAt)
        evidence = try container.decode(AgentObservationEvidence.self, forKey: .evidence)
        payload = try container.decode(AgentObservationPayload.self, forKey: .payload)
        orderingStream = try container.decodeIfPresent(OrderingStream.self, forKey: .orderingStream)
        executor = nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(occurredAt, forKey: .occurredAt)
        try container.encode(observedAt, forKey: .observedAt)
        try container.encode(evidence, forKey: .evidence)
        try container.encode(payload, forKey: .payload)
        try container.encodeIfPresent(orderingStream, forKey: .orderingStream)
    }
}
