import Foundation
import SlashVibeDomain

/// All Session runtime records that Agent Monitor keeps in Application.
///
/// Two tables joined by sessionID (design/perception.md A1 "Three-layer adjudication"):
/// - **Content table** (`contentRecords`): `AgentPresence` + content-side reconciliation bookkeeping
///   (`SessionObservationState`) — turn tree, priority, in-stream clock;
/// - **Presence table** (`presenceRecords`): presence facts (`SessionPresenceRecord`) —
///   contact ledger and probe binding. The presence table's keys are a subset of the content table's keys (a probe builds no row for an unknown session).
///
/// Display is derived by a formula (design/perception.md A1 "display formula"):
///
///     display = present ∧ fresh
///
/// There is no slot state machine: the three phases exposed by `sessions` (candidate / present / ended) are a **view computed from the
/// join result** — candidate = content row ∧ never contacted, not a stored phase — read by diagnostics and tests,
/// not writable state. Both present and ended are computed results of the `PresenceFacts` criteria on (facts, judgment clock),
/// and are not persisted.
public struct AgentPresenceIndex: Sendable, Equatable {

    /// Content table row: content and content-side reconciliation bookkeeping.
    public struct ContentRecord: Sendable, Equatable {
        public var presence: AgentPresence
        public var state: SessionObservationState

        public init(presence: AgentPresence, state: SessionObservationState) {
            self.presence = presence
            self.state = state
        }
    }

    /// Join result (read view): content row ∧ presence row; a nil `presenceRow` means never contacted.
    public struct Record: Sendable, Equatable {
        public var presence: AgentPresence
        public var state: SessionObservationState
        public var presenceRow: SessionPresenceRecord?

        public init(
            presence: AgentPresence,
            state: SessionObservationState,
            presenceRow: SessionPresenceRecord?
        ) {
            self.presence = presence
            self.state = state
            self.presenceRow = presenceRow
        }
    }

    /// Derived phase view:
    /// - `.candidate`: never contacted (only an existence declaration from file discovery / SessionStart), never projected;
    /// - `.present`: present — contact within the window ∧ no source-side end later than the contact; display must also pass the freshness term;
    /// - `.ended`: previously contacted but ended (source-side end ?? computed contact expiry, see `PresenceFacts.expiry`).
    public enum PresencePhase: Sendable, Equatable {
        case candidate(presence: AgentPresence, state: SessionObservationState)
        case present(presence: AgentPresence, state: SessionObservationState)
        case ended(presence: AgentPresence, endedAt: Date)
    }

    public private(set) var contentRecords: [SessionID: ContentRecord]
    public private(set) var presenceRecords: [SessionID: SessionPresenceRecord]

    /// Content clock: the arrival time of the most recent input (observation `observedAt` / liveness
    /// `checkedAt`). The `now` of the activity window and the display formula's freshness term — derived display only advances with input and
    /// does not read the wall clock; a session leaving the window converges on the next tick. A late input does not roll it back.
    public private(set) var latestInputAt: Date?

    /// Probe tick clock: the most recent liveness `checkedAt`, advancing only with probes. The judgment clock for the holding window and freezing
    /// — the holding window decays with the probe cadence ((threshold+1)×interval), and observation arrival does not advance it
    /// (a GUI-held session is not judged dead by a mere observation gap).
    public private(set) var latestProbeAt: Date?

    /// The only construction point for the two judgment clocks: criteria read clocks only through here, and call sites do not assemble them on their own.
    public var judgmentClocks: JudgmentClocks {
        JudgmentClocks(
            probe: latestProbeAt ?? .distantPast,
            content: latestInputAt ?? .distantPast)
    }

    public init() {
        contentRecords = [:]
        presenceRecords = [:]
        latestInputAt = nil
        latestProbeAt = nil
    }

    // MARK: - Views

    public var sessions: [SessionID: PresencePhase] {
        let clocks = judgmentClocks
        return contentRecords.mapValues { content in
            Self.phase(
                of: content,
                presenceRow: presenceRecords[content.presence.id],
                clocks: clocks)
        }
    }

    public subscript(sessionID: SessionID) -> Record? {
        guard let content = contentRecords[sessionID] else { return nil }
        return Record(
            presence: content.presence,
            state: content.state,
            presenceRow: presenceRecords[sessionID])
    }

    /// The phase is computed on the fly from the judgment clock: present and ended are both views derived from contact facts relative to the judgment clock,
    /// not stored state.
    static func phase(
        of content: ContentRecord,
        presenceRow: SessionPresenceRecord?,
        clocks: JudgmentClocks
    ) -> PresencePhase {
        let policy = PresenceWindowPolicy()
        guard let row = presenceRow, row.facts.hasContact else {
            return .candidate(presence: content.presence, state: content.state)
        }
        if row.facts.isPresent(clocks, policy: policy) {
            return .present(presence: content.presence, state: content.state)
        }
        return .ended(
            presence: content.presence,
            endedAt: row.facts.expiry(policy: policy)
                ?? content.state.latestAcceptedOccurredAt
        )
    }

    /// Present Presences (phase `.present`); display order is not promised.
    public var presentPresences: [SessionID: AgentPresence] {
        let clocks = judgmentClocks
        let policy = PresenceWindowPolicy()
        return contentRecords.compactMapValues { content in
            guard let row = presenceRecords[content.presence.id],
                  row.facts.isPresent(clocks, policy: policy) else {
                return nil
            }
            return content.presence
        }
    }

    /// Candidate Presences that were never contacted; used only by diagnostics and tests, and do not enter the snapshot.
    public var candidatePresences: [SessionID: AgentPresence] {
        contentRecords.compactMapValues { content in
            hasEverBeenInContact(content.presence.id) ? nil : content.presence
        }
    }

    /// All Presences; used for history backtracking and diagnostics.
    public var allPresences: [SessionID: AgentPresence] {
        contentRecords.mapValues(\.presence)
    }

    /// Derived display set: display = present ∧ fresh. The snapshot projection reads this view.
    public var shownPresences: [SessionID: AgentPresence] {
        let clocks = judgmentClocks
        return contentRecords.compactMapValues { content in
            Self.isShown(
                content,
                presenceRow: presenceRecords[content.presence.id],
                clocks: clocks)
                ? content.presence : nil
        }
    }

    public func isShown(_ sessionID: SessionID) -> Bool {
        guard let content = contentRecords[sessionID] else { return false }
        return Self.isShown(
            content,
            presenceRow: presenceRecords[sessionID],
            clocks: judgmentClocks)
    }

    private static func isShown(
        _ content: ContentRecord,
        presenceRow: SessionPresenceRecord?,
        clocks: JudgmentClocks
    ) -> Bool {
        presenceRow?.facts.isShown(
            clocks,
            lastActivityAt: content.presence.lastActivityAt,
            freshness: SessionFreshnessPolicy(),
            policy: PresenceWindowPolicy()
        ) ?? false
    }

    /// Join view: whether this session was ever contacted (the presence row exists and the ledger has had a contact). The criterion for "never-contacted
    /// candidate" — content row ∧ ¬ever contacted (design/perception.md A1 "Three-layer adjudication").
    public func hasEverBeenInContact(_ sessionID: SessionID) -> Bool {
        presenceRecords[sessionID]?.facts.hasContact ?? false
    }

    // MARK: - Bookkeeping write-back

    /// Write a content row (create or overwrite); does not touch the presence table. All write-back of the content axis (observation merge, zombie-turn
    /// death judgment, write-back closing) goes through here.
    mutating func upsert(presence: AgentPresence, state: SessionObservationState) {
        let record = ContentRecord(presence: presence, state: state)
        Self.checkContentInvariants(sessionID: presence.id, record: record)
        contentRecords[presence.id] = record
    }

    /// Write a presence row (contact bookkeeping / probe binding / sourceEnd). A presence row has no lifecycle independent of content:
    /// the content row must already exist — neither probes nor late contacts build rows for an unknown session.
    mutating func upsertPresence(_ sessionID: SessionID, row: SessionPresenceRecord) {
        precondition(
            contentRecords[sessionID] != nil,
            "presence row requires an existing content row"
        )
        presenceRecords[sessionID] = row
    }

    /// Traceless removal: delete both rows (source-side end of a never-contacted candidate, candidate sweep, the whole-record
    /// reset of a direct reopen). The rebuild of the presence row is done by the subsequent presence-axis bookkeeping, not patched in at the removal.
    mutating func remove(_ sessionID: SessionID) {
        contentRecords[sessionID] = nil
        presenceRecords[sessionID] = nil
    }

    /// The content clock only moves forward (arrival-time axis); a late input (earlier fact time) does not roll it back.
    mutating func advanceClock(to time: Date) {
        if let latestInputAt, latestInputAt >= time { return }
        latestInputAt = time
    }

    /// The probe tick clock only moves forward; called only by liveness events, and observation arrival does not advance it.
    mutating func advanceProbeClock(to time: Date) {
        if let latestProbeAt, latestProbeAt >= time { return }
        latestProbeAt = time
    }

    /// Tick-level close-out, run after reduction of both kinds of input (observation / liveness): expiry and presence are
    /// computed criteria with no wrap-up writes; the close-out is left with only the candidate sweep — never contacted ∧ out of window → delete the record
    /// (a phantom SessionStart structurally cannot outlive one window).
    mutating func settle() {
        sweepNeverContacted(now: latestInputAt ?? .distantPast, freshness: SessionFreshnessPolicy())
    }

    /// Candidate sweep: never contacted ∧ out of window → delete the record. Display ⟹ present ⟹ ever contacted, so the sweep cannot touch
    /// a displayed session; records that were ever contacted are not swept — end-not-flipped and next-day reopen rely on
    /// the record being kept, and leaving the window only hides. Age basis: use the activity time if there is a turn, otherwise the most recently
    /// accepted fact time (a phantom SessionStart).
    mutating func sweepNeverContacted(now: Date, freshness: SessionFreshnessPolicy) {
        for (sessionID, record) in contentRecords where !hasEverBeenInContact(sessionID) {
            let activity = record.presence.lastActivityAt
                ?? record.state.latestAcceptedOccurredAt
            if freshness.windowStale(activity, now: now) {
                remove(sessionID)
            }
        }
    }

    /// Invariant within a content row: turn key sync is the content row's own business (turns and turnStates live together in
    /// the content row; the presence table holds no turn keys).
    private static func checkContentInvariants(sessionID: SessionID, record: ContentRecord) {
        precondition(
            record.presence.id == sessionID,
            "presence must match its registry session ID"
        )
        precondition(
            Set(record.presence.turns.keys) == Set(record.state.turnStates.keys),
            "presence turns and observation state turns must cover the same TurnIDs"
        )
    }
}
