import Foundation

/// Presence facts (design/perception.md "A2.2 End and presence contact"): a session's contact,
/// source-side end, and freeze start. Only observations are recorded and no verdict is materialized — expiry and presence are the computed results of
/// `expiry` / `isPresent` over (facts, judgment clock). Both judgment clocks are on the arrival-time axis:
/// the probe-beat clock (checkedAt, advanced only by probes) evaluates the hold window and freeze, and the content clock
/// (observedAt / checkedAt, advanced by all inputs) evaluates the activity window and freshness.
///
/// A contact carries two timestamps: `contactAt` for same-source comparison (probe = beat time `checkedAt`,
/// direct = fact time `occurredAt`), and `arrivedAt` for the judgment window (arrival time); the window is
/// fixed by policy at refresh (hold follows binding reliability, activity is a constant).
///
/// The sole writer of `endedAt` is the source-side end (SessionEnd / archive eviction) — expiry is not persisted,
/// and a computed value can never override a declaration. The freeze start is the fact that a channel declares "cannot see it this beat": during
/// the freeze the hold window is evaluated pinned at the start point, and a continuous freeze beyond the cap = the whole probe surface has died, returning to the live clock.
public struct PresenceFacts: Sendable, Equatable {

    public struct Contact: Sendable, Equatable {
        /// Contact time: probe = beat time, direct = fact time. Used for same-source comparison and end comparison.
        public let contactAt: Date

        /// Arrival time. Used by the judgment window (arrival-time axis, locally generated, monotonic, no truncation).
        public let arrivedAt: Date

        /// The effective window of this contact, fixed by policy at refresh.
        public let window: TimeInterval

        public init(contactAt: Date, arrivedAt: Date, window: TimeInterval) {
            precondition(window > 0, "contact window must be positive")
            self.contactAt = contactAt
            self.arrivedAt = arrivedAt
            self.window = window
        }
    }

    /// Hold contact: the most recent probe alive.
    public private(set) var holdContact: Contact?

    /// Activity contact: the most recent direct activity report.
    public private(set) var activityContact: Contact?

    /// Fact time of the source-side end. The sole writer is `noteSourceEnd`.
    public private(set) var endedAt: Date?

    /// Start of the continuous freeze; cleared on alive / absent.
    public private(set) var frozenSince: Date?

    public init(
        holdContact: Contact? = nil,
        activityContact: Contact? = nil,
        endedAt: Date? = nil,
        frozenSince: Date? = nil
    ) {
        self.holdContact = holdContact
        self.activityContact = activityContact
        self.endedAt = endedAt
        self.frozenSince = frozenSince
    }

    // MARK: - Fact view

    /// Ever contacted: any contact was recorded. Only records that have been contacted have "end" and "reopen".
    public var hasContact: Bool {
        holdContact != nil || activityContact != nil
    }

    /// Latest contact time (the contactAt of any contact).
    public var latestContactAt: Date? {
        [holdContact?.contactAt, activityContact?.contactAt]
            .compactMap { $0 }
            .max()
    }

    // MARK: - Criteria (computed, not persisted)

    /// Expiry = source-side end ?? the computed expiry of the last contact (arrival time + window).
    /// nil if never contacted.
    public func expiry(policy: PresenceWindowPolicy) -> Date? {
        if let endedAt { return endedAt }
        return [holdContact, activityContact]
            .compactMap { $0 }
            .map { $0.arrivedAt.addingTimeInterval($0.window) }
            .max()
    }

    /// Presence = a contact exists ∧ no source-side end later than that contact ∧ (hold in window ∨ activity in window).
    /// For clock semantics see `JudgmentClocks`: the hold window follows the probe-beat clock (observation arrival does not advance it,
    /// so a GUI-held session is not declared dead by a mere observation gap), and the activity window follows the content clock.
    public func isPresent(_ clocks: JudgmentClocks, policy: PresenceWindowPolicy) -> Bool {
        guard hasContact else { return false }
        if let endedAt, let latest = latestContactAt, endedAt > latest {
            return false
        }
        return isHeld(probeNow: clocks.probe, policy: policy) || isEmitting(now: clocks.content)
    }

    /// Display = present ∧ fresh. A missing activity time (no turn evidence) counts as fresh, adding no new block.
    public func isShown(
        _ clocks: JudgmentClocks,
        lastActivityAt: Date?,
        freshness: SessionFreshnessPolicy,
        policy: PresenceWindowPolicy
    ) -> Bool {
        guard isPresent(clocks, policy: policy) else { return false }
        guard let lastActivityAt else { return true }
        return !freshness.windowStale(lastActivityAt, now: clocks.content)
    }

    /// The hold contact is within the window (relative to the probe-beat clock). During a freeze the judgment is pinned at the freeze start (not seen
    /// is not declared dead); a continuous freeze beyond the cap = the whole probe surface of that session has died, and evaluation returns to the live clock.
    private func isHeld(probeNow: Date, policy: PresenceWindowPolicy) -> Bool {
        guard let hold = holdContact else { return false }
        let effectiveNow: Date
        if let frozenSince {
            effectiveNow = probeNow.timeIntervalSince(frozenSince) >= policy.frozenCap
                ? probeNow
                : frozenSince
        } else {
            effectiveNow = probeNow
        }
        return effectiveNow < hold.arrivedAt.addingTimeInterval(hold.window)
    }

    /// The activity contact is within the window (content clock, arrival-time axis).
    private func isEmitting(now: Date) -> Bool {
        guard let activity = activityContact else { return false }
        return now < activity.arrivedAt.addingTimeInterval(activity.window)
    }

    // MARK: - Bookkeeping (writes facts only)

    /// Probe alive: refresh the hold contact and lift the freeze.
    public mutating func noteHoldAlive(
        at checkedAt: Date,
        reliability: ProbeSignalReliability,
        policy: PresenceWindowPolicy
    ) {
        frozenSince = nil
        holdContact = Contact(
            contactAt: checkedAt,
            arrivedAt: checkedAt,
            window: policy.holdWindow(for: reliability)
        )
    }

    /// Probe absent: lift the freeze, and the contact decays in place (the verdict goes through the global judgment clock).
    public mutating func noteProbeAbsent() {
        frozenSince = nil
    }

    /// Probe frozen: record the continuous-freeze start (counted from the first beat).
    public mutating func noteFrozen(at now: Date) {
        if frozenSince == nil { frozenSince = now }
    }

    /// A direct activity report: refresh the activity contact. Accept only reports whose fact time is later than the existing activity contact
    /// (content times arrive out of order, and a late report does not roll back). Returns whether it was recorded.
    @discardableResult
    public mutating func noteDirectActivity(
        contactAt: Date,
        arrivedAt: Date,
        policy: PresenceWindowPolicy
    ) -> Bool {
        guard contactAt > (activityContact?.contactAt ?? .distantPast) else { return false }
        activityContact = Contact(
            contactAt: contactAt,
            arrivedAt: arrivedAt,
            window: policy.activityWindow
        )
        return true
    }

    /// Source-side end (SessionEnd / archive eviction): the sole writer of `endedAt`. An end not later than
    /// the latest contact is a stale fact and is not written.
    @discardableResult
    public mutating func noteSourceEnd(at endedAt: Date) -> Bool {
        guard endedAt > (latestContactAt ?? .distantPast) else { return false }
        self.endedAt = endedAt
        return true
    }
}
