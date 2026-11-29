import Foundation
import SlashVibeDomain

/// The priority Application uses to decide which observation to adopt for the same field.
///
/// `occurredAt` is the primary basis; when fact times are equal, a direct event takes precedence over a
/// persisted record. `observedAt` is only used for real-time judgment and does not take part in choosing business content.
public struct ObservationPriority: Sendable, Equatable {
    public let occurredAt: Date
    public let evidence: AgentObservationEvidence

    public init(
        occurredAt: Date,
        evidence: AgentObservationEvidence
    ) {
        self.occurredAt = occurredAt
        self.evidence = evidence
    }

    public func isHigher(than existing: Self) -> Bool {
        if occurredAt != existing.occurredAt {
            return occurredAt > existing.occurredAt
        }

        return evidence == .directEvent
            && existing.evidence == .persistedRecord
    }
}
