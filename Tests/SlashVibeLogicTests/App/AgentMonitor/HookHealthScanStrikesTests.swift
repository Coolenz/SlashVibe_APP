import Testing
@testable import SlashVibeInfrastructure

/// HookHealthScanStrikes: healthy resets, consecutive failures accumulate, reaching the threshold auto-closes and clears the account.
@Suite struct HookHealthScanStrikesTests {

    @Test
    func consecutiveFailuresReachThresholdAndReset() {
        var strikes = HookHealthScanStrikes(autoDisableThreshold: 2)
        // A single failed beat only accumulates and does not turn off: booked as 1.
        #expect(strikes.recordUnhealthy(providers: ["codex"]).isEmpty)
        #expect(strikes.strikes == ["codex": 1])
        #expect(strikes.recordUnhealthy(providers: ["codex"]) == ["codex"])
        // Account cleared: later failures accumulate from scratch and do not trigger in a chain
        #expect(strikes.recordUnhealthy(providers: ["codex"]).isEmpty)
        #expect(strikes.strikes == ["codex": 1])
    }

    @Test
    func recoveredProviderResetsStreak() {
        var strikes = HookHealthScanStrikes(autoDisableThreshold: 2)
        #expect(strikes.recordUnhealthy(providers: ["claude", "codex"]).isEmpty)
        // This tick only codex is unhealthy: claude recovers and resets; codex reaches the threshold on its second consecutive tick and triggers auto-close
        #expect(strikes.recordUnhealthy(providers: ["codex"]) == ["codex"])
        #expect(strikes.strikes.isEmpty)
        // claude fails again and accumulates from zero
        #expect(strikes.recordUnhealthy(providers: ["claude"]).isEmpty)
        #expect(strikes.strikes == ["claude": 1])
        // A healthy beat likewise breaks the consecutive failures: codex fails again but accumulates from zero.
        #expect(strikes.recordUnhealthy(providers: ["codex"]).isEmpty)
        #expect(strikes.recordUnhealthy(providers: []).isEmpty)
        #expect(strikes.recordUnhealthy(providers: ["codex"]).isEmpty)
        #expect(strikes.strikes == ["codex": 1])
    }
}
