import Foundation
import SlashVibeDomain
import Testing

/// `SessionFreshnessPolicy` activity-window criteria: admission (`windowEligible`) and over-age eviction
/// (`windowStale`) share the same window and inclusive boundary, so the window edge is seamless; a missing activity value is let through or skipped by source semantics.
@Suite struct SessionFreshnessPolicyTests {

    private let now = Date(timeIntervalSince1970: 1_783_000_000)
    private let window: TimeInterval = 24 * 60 * 60
    private var policy: SessionFreshnessPolicy { SessionFreshnessPolicy(recentWindow: window) }

    /// Covers both edges of the window and the far side: a future value, inside, exactly on the edge (inclusive), one second outside, far beyond.
    @Test(arguments: [
        (-3_600.0, true),
        (-1.0, true),
        (0.0, true),
        (86_399.0, true),
        (86_400.0, true),
        (86_401.0, false),
        (604_800.0, false),
    ])
    func eligibleAndStaleAreComplementary(ageSeconds: TimeInterval, eligible: Bool) {
        let activity = now.addingTimeInterval(-ageSeconds)
        #expect(policy.windowEligible(activity, missing: .skip, now: now) == eligible)
        #expect(policy.windowStale(activity, now: now) == !eligible)
    }

    @Test
    func missingActivityFollowsSourceSemantics() {
        #expect(policy.windowEligible(nil, missing: .admit, now: now))
        #expect(!policy.windowEligible(nil, missing: .skip, now: now))
    }
}
