import Foundation
import SlashVibeDomain

/// Presence table row (design/perception.md "A2.1 Bookkeeping"): the presence facts of one
/// Session — contact ledger and probe binding, joined to the content table by sessionID
/// (`AgentPresenceIndex.ContentRecord`).
///
/// Rows are created and rewritten by presence-axis bookkeeping (contact bookkeeping, probes accepted by the guard, the sourceEnd of a previously contacted session);
/// a probe binding alone in a row does not count as contact — never contacted ⟺ the contact ledger has no contact at all.
public struct SessionPresenceRecord: Sendable, Equatable {

    /// The sole home of presence facts: contact, source-side end, freeze start.
    public var facts: PresenceFacts

    /// Probe binding (identity and monotonic guard).
    public var liveness: SessionProcessLivenessState?

    public init(
        facts: PresenceFacts = PresenceFacts(),
        liveness: SessionProcessLivenessState? = nil
    ) {
        self.facts = facts
        self.liveness = liveness
    }
}
