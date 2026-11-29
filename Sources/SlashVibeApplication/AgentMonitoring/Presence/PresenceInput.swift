import Foundation
import SlashVibeDomain

/// Entry vocabulary of Agent Monitor presence bookkeeping: the only channel by which an input lands on the contact ledger
/// (design/perception.md "A2.1 Bookkeeping" "A2.2 End and presence contact").
///
/// Each of the four inputs can only prove its own kind of fact:
/// - **contact**: a direct activity message — the only input that can refresh activity contact, carrying the fact time
///   and the arrival time;
/// - **probe**: a probe tick. The merged judgment (`ProbeMerge`) is already done at the evidence source outlet — alive
///   refreshes holding contact, absent only clears freeze, frozen records the freeze start;
/// - **sourceEnd**: an explicit source-side end — it can only declare death and proves no presence;
/// - **tick**: a fact-free clock tick that only advances the judgment clock (the arrival-time axis).
///
/// Existence declarations (SessionStart bundle / file discovery) have no corresponding case: they open content rows but write no
/// presence facts (the phantom invariant, design/perception.md "A2.1 Bookkeeping") — persisted evidence
/// structurally cannot reach the presence table.
///
/// The characterization of payloads is centralized in this type's `contact(from:)` and `contentDecision(for:in:)`:
/// which payloads constitute proof of activity and which cannot reopen an end live in this one switch, and provider
/// adapters do not characterize on their own.
///
/// Per-record bookkeeping goes through `apply(to:)`; clock advance and the wrap-up after each probe go through
/// `PresenceReducer.ingest`; content admission judgment goes through `contentDecision(for:in:)`.
/// The zombie-turn check is in `LivenessReducer` (it belongs to the content layer, design/perception.md
/// "A2.4 Zombie-turn check").
public enum PresenceInput {

    /// Direct activity message: fact time (same-source comparison) + arrival time (judgment window).
    case contact(SessionID, contactAt: Date, arrivedAt: Date)

    /// A probe tick event (merged judgment and tick time).
    case probe(SessionLivenessEvent)

    /// Fact time + arrival time of an explicit source-side end (SessionEnd / archive eviction).
    case sourceEnd(SessionID, endedAt: Date, arrivedAt: Date)

    /// A fact-free clock tick: the carrier of judgment clock advance (the observation's `observedAt`).
    case tick(arrivedAt: Date)

    /// Content admission judgment (design/perception.md "A2.3 Revoking an end"):
    /// the disposition of one observation relative to an ended record (derived: previously contacted ∧ now not present).
    /// The content fold consumes this judgment to perform a reset or refuse the merge, and does not read the contact ledger directly.
    public enum ContentDecision: Sendable, Equatable {
        /// The record is present or never contacted: normal content merge.
        case merge
        /// The record has ended and this one cannot reopen it: the content fold refuses the merge. `duplicate` true means
        /// replay / duplicate (non-direct evidence and fact time not earlier than the expiry), otherwise it is stale.
        case stale(duplicate: Bool)
        /// An ended record receives a direct input later than the expiry: the content fold resets the whole record and rebuilds.
        case revive
    }

    /// Judge whether an observation constitutes a contact: direct evidence ∧ activity payload.
    ///
    /// `.turn` / `.activity` only trigger on real user input / real tool execution; `.session`
    /// (started / descriptor / jumpAnchor) comes from the SessionStart bundle, which transient /
    /// enumeration processes also trigger (Claude
    /// [#23932](https://github.com/anthropics/claude-code/issues/23932) phantom)
    /// → not proof of activity, and a phantom session is structurally never present.
    public static func contact(from observation: AgentObservation) -> PresenceInput? {
        guard observation.evidence == .directEvent else { return nil }
        switch observation.payload {
        case .turn, .activity:
            return .contact(
                observation.sessionID,
                contactAt: observation.occurredAt,
                arrivedAt: observation.observedAt
            )
        case .session:
            return nil
        }
    }

    /// Content admission judgment. The criterion shares one source with bookkeeping (the computed expiry of `PresenceFacts`):
    /// only direct evidence whose fact time is not earlier than the expiry (source-side end ?? computed expiry)
    /// can reopen an end; duplicate end / policy snapshot / session shape cannot reopen.
    public static func contentDecision(
        for observation: AgentObservation,
        in index: AgentPresenceIndex
    ) -> ContentDecision {
        guard let row = index.presenceRecords[observation.sessionID],
              row.facts.hasContact else {
            return .merge
        }
        let policy = PresenceWindowPolicy()
        if row.facts.isPresent(index.judgmentClocks, policy: policy) {
            return .merge
        }
        let expiry = row.facts.expiry(policy: policy) ?? .distantPast
        let duplicate = observation.evidence != .directEvent && observation.occurredAt >= expiry
        guard observation.evidence == .directEvent, observation.occurredAt >= expiry else {
            return .stale(duplicate: duplicate)
        }
        switch observation.payload {
        case .session(.ended), .session(.approvalPolicy), .session(.surface):
            return .stale(duplicate: duplicate)
        case .session, .turn, .activity:
            return .revive
        }
    }

    /// Record the input onto the presence row's contact ledger (`SessionPresenceRecord.facts`).
    ///
    /// Returns whether it was booked: when the contact's fact time is not later than the activity contact's contact moment (content time
    /// arriving out of order) it does not roll back and is not booked; probe / sourceEnd are always booked (a source-side end only lands `endedAt`
    /// if later than the latest contact); tick has no per-record bookkeeping.
    @discardableResult
    public func apply(to facts: inout PresenceFacts) -> Bool {
        let policy = PresenceWindowPolicy()
        switch self {
        case let .contact(_, contactAt, arrivedAt):
            return facts.noteDirectActivity(contactAt: contactAt, arrivedAt: arrivedAt, policy: policy)
        case let .probe(event):
            switch event.liveness {
            case let .alive(_, reliability):
                facts.noteHoldAlive(at: event.checkedAt, reliability: reliability, policy: policy)
            case .absent:
                facts.noteProbeAbsent()
            case .frozen:
                facts.noteFrozen(at: event.checkedAt)
            }
            return true
        case let .sourceEnd(_, endedAt, _):
            return facts.noteSourceEnd(at: endedAt)
        case .tick:
            return true
        }
    }
}
