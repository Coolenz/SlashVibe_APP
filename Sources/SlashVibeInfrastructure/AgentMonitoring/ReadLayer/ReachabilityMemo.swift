import Foundation

/// The memo of one reachability probe (design/mechanisms.md "Process probes"): the first reader of a round runs the probe, and every
/// reader within the TTL gets the same value.
///
/// A manifest TTL tick can deliver hundreds of entries and the admission gate decides each one; without the memo that would be one
/// probe per entry. The TTL is shorter than any engine cadence, so one round sees one probe and the next round probes again.
/// The owner is an actor, so reads are serialized except across the probe's own suspension: two readers that meet an expired memo may
/// each run the probe once, and the later result stays. The fact is best effort and needs no mutual exclusion.
struct ReachabilityMemo<Value> {

    /// How long one probe result serves its readers. Computed, because a generic type has no static storage.
    static var roundTTL: TimeInterval { 1 }

    private let ttl: TimeInterval
    private var cached: (value: Value, at: Date)?

    init(ttl: TimeInterval = ReachabilityMemo.roundTTL) {
        self.ttl = ttl
    }

    /// The value memoized for the current round: nil when nothing is memoized or the TTL has passed since it was.
    func memoized(now: Date) -> Value? {
        guard let cached, now.timeIntervalSince(cached.at) < ttl else { return nil }
        return cached.value
    }

    /// Serves `value` to the readers within the TTL that starts at `now`.
    mutating func memoize(_ value: Value, now: Date) {
        cached = (value, now)
    }
}
