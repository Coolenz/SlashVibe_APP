import Foundation
import SlashVibeDomain
import Testing

/// `PresenceFacts`: single ownership of presence facts and criteria (design/perception.md "End and presence contact",
/// the probe validity and the activity validity). Facts record observations only (contact, source-side end, freeze start); expiry and presence are
/// computed from (facts, judgment clock) and are not persisted.
@Suite struct PresenceFactsTests {

    private let base = Date(timeIntervalSince1970: 1_783_000_000)
    private let policy = PresenceWindowPolicy()

    // MARK: - Contact refresh and presence (the judgment window runs on the arrival timeline)

    @Test
    func holdRefreshMakesPresentUntilWindowEnd() {
        var facts = PresenceFacts()
        #expect(!facts.hasContact)
        facts.noteHoldAlive(at: base, reliability: .bestEffort, policy: policy)
        let ttl = policy.holdWindow(for: .bestEffort)

        #expect(facts.hasContact)
        #expect(facts.isPresent(JudgmentClocks(probe: base.addingTimeInterval(ttl - 1), content: .distantPast), policy: policy))
        #expect(!facts.isPresent(JudgmentClocks(probe: base.addingTimeInterval(ttl), content: .distantPast), policy: policy))
    }

    @Test
    func directActivityRefreshesOnlyWhenLater() {
        var facts = PresenceFacts()
        let applied = facts.noteDirectActivity(
            contactAt: base.addingTimeInterval(10), arrivedAt: base.addingTimeInterval(10), policy: policy)
        let earlierIgnored = facts.noteDirectActivity(
            contactAt: base.addingTimeInterval(5), arrivedAt: base.addingTimeInterval(11), policy: policy)
        let sameIgnored = facts.noteDirectActivity(
            contactAt: base.addingTimeInterval(10), arrivedAt: base.addingTimeInterval(12), policy: policy)
        #expect(applied)
        #expect(!earlierIgnored)
        #expect(!sameIgnored)
        #expect(facts.activityContact?.contactAt == base.addingTimeInterval(10))
        #expect(facts.activityContact?.arrivedAt == base.addingTimeInterval(10))
    }

    @Test
    func activityWindowRunsOnArrivalAxis() {
        // The judgment window reads arrival time: if the same message arrives late, the window counts from the arrival moment.
        var facts = PresenceFacts()
        facts.noteDirectActivity(
            contactAt: base, arrivedAt: base.addingTimeInterval(3_600), policy: policy)
        #expect(facts.isPresent(JudgmentClocks(probe: .distantPast, content: base.addingTimeInterval(3_600 + policy.activityWindow - 1)), policy: policy))
        #expect(!facts.isPresent(JudgmentClocks(probe: .distantPast, content: base.addingTimeInterval(3_600 + policy.activityWindow)), policy: policy))
    }

    // MARK: - Expiry computed on demand (not persisted)

    @Test
    func sourceEndOutranksDerivedExpiry() {
        // Source-side end is a fact: computed expiry can never override the declaration.
        var facts = PresenceFacts()
        facts.noteDirectActivity(
            contactAt: base.addingTimeInterval(10), arrivedAt: base.addingTimeInterval(10), policy: policy)
        facts.noteSourceEnd(at: base.addingTimeInterval(20))
        #expect(facts.expiry(policy: policy) == base.addingTimeInterval(20))
    }
}
