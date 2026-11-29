import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeApplication

/// Probe signal reliability self-declaration (design/perception.md, "A2.2 End and presence contact"): the hold window
/// follows the reliability declared by the bound channel, and the core reduction does not know the provider; reliability and identity type are not derived from each other.
@Suite struct ProbeSignalReliabilityTests {

    private let baseTime = Date(timeIntervalSince1970: 1_783_000_000)

    @Test
    func thresholdFollowsDeclaredReliability() {
        #expect(ProbeSignalReliability.authoritative.toleratedAbsences == 1)
        #expect(ProbeSignalReliability.bestEffort.toleratedAbsences == 2)
    }

    @Test
    func holdWindowFollowsDeclaredReliabilityNotIdentityKind() {
        // The hold window looks only at the reliability declared by the channel: the same identity type paired with authoritative / external-probe
        // declarations has different TTLs.
        let policy = PresenceWindowPolicy()
        #expect(policy.holdWindow(for: .authoritative) == 2 * policy.probeInterval)
        #expect(policy.holdWindow(for: .bestEffort) == 3 * policy.probeInterval)

        var kernelVerified = PresenceFacts()
        kernelVerified.noteHoldAlive(at: baseTime, reliability: .authoritative, policy: policy)
        var probed = PresenceFacts()
        probed.noteHoldAlive(at: baseTime, reliability: .bestEffort, policy: policy)
        #expect(kernelVerified.holdContact?.window == policy.holdWindow(for: .authoritative))
        #expect(probed.holdContact?.window == policy.holdWindow(for: .bestEffort))
    }
}
