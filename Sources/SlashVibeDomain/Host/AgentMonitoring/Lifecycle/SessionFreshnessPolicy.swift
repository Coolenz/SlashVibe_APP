import Foundation

/// Single source for freshness-axis values (pure function): the activity-window criterion. Answers "is the latest real activity inside the window",
/// orthogonal to the presence axis (`PresenceFacts`) — a perceivable session outside the window is still hidden.
///
/// Three call sites share the same window with the same inclusive boundary: ingress's discovery window (`windowEligible`, deciding which files to watch),
/// ingress's stop-tail criterion (`windowStale`), and the display formula's fresh item
/// (`PresenceFacts.isShown`). Activity exactly on the window edge is admitted and not stale.
///
/// The semantics of a missing activity value are resolved and passed in by ingress per source — hold-type sources (Claude registry: process hold
/// is a stronger presence signal than time) pass; index-type sources (Codex threads rows) skip and wait for re-delivery.
public struct SessionFreshnessPolicy: Sendable {

    /// Discovery semantics when a manifest entry lacks an activity value, resolved by ingress per source.
    public enum MissingActivity: Sendable, Equatable {
        /// Pass: the source's own hold / presence signal is stronger than time.
        case admit
        /// Skip: a missing activity value is undecidable; wait for the TTL re-delivery to re-evaluate.
        case skip
    }

    public let recentWindow: TimeInterval

    public init(recentWindow: TimeInterval = AgentMonitorConstants.recentSessionWindow) {
        self.recentWindow = recentWindow
    }

    public func windowEligible(
        _ activity: Date?, missing: MissingActivity, now: Date
    ) -> Bool {
        guard let activity else { return missing == .admit }
        return activity >= now.addingTimeInterval(-recentWindow)
    }

    /// Staleness criterion (meaningful only when the activity value is known; missing = undecidable and not stale, wait for manifest re-delivery to fill in the value).
    public func windowStale(_ activity: Date, now: Date) -> Bool {
        activity < now.addingTimeInterval(-recentWindow)
    }
}
