import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite(.timeLimit(.minutes(1))) struct TokenProjectionOrderingTests {
    @Test func delayedUsageReadCannotRestoreOlderSlotsOrQuota() async throws {
        let quota = AgentQuotaCoordinator(sources: [])
        let initial = AgentQuotaSnapshot(
            agentId: AgentQuotaCoordinator.claudeCodeAgentID, observedAt: Date(),
            primary: .init(usedPercent: 10, windowMinutes: 300)
        )
        await quota.ingest(initial)
        // Only Claude running: Claude quota + Claude monthly Usage, and the second slot triggers a delayed Usage read.
        let runtime = TokenWidgetRuntimeCoordinator()
        await runtime.update([.claude])
        let usage = DelayedUsage()
        let projection = AgentQuotaTokenMetricsProjection(
            coordinator: quota, apiUsageReader: usage, runtime: runtime
        )
        let stream = await projection.makeTokenMetricsStream()
        let collected = ProjectionSamples()
        let consumer = Task { for await sample in stream { await collected.append(sample) } }
        await usage.waitUntilStarted()
        var next = initial
        next.observedAt = initial.observedAt.addingTimeInterval(1)
        next.primary = .init(usedPercent: 90, windowMinutes: 300)
        await quota.ingest(next)
        // Both running: Codex quota + Claude quota, with Claude moving to the second slot.
        await runtime.update([.claude, .codex])
        var sawLatest = false
        // The polling window must cover the stream projection scheduling delay under full load (concurrent test sharding), and exits on a hit.
        for _ in 0..<300 {
            if let last = await collected.last(), last.providers.map(\.billingKind) == [.fixed, .fixed],
               last.providers.last?.expandedPrimaryValue == 10 { sawLatest = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(sawLatest)
        let checkpoint = await collected.count()
        await usage.release()
        try await Task.sleep(for: .milliseconds(150))
        let after = await collected.after(checkpoint)
        #expect(after.allSatisfy { $0.providers.map(\.billingKind) == [.fixed, .fixed] && $0.providers.last?.expandedPrimaryValue == 10 })
        let last = await collected.last()
        #expect(last?.providers.map(\.billingKind) == [.fixed, .fixed])
        #expect(last?.providers.last?.expandedPrimaryValue == 10)
        consumer.cancel()
        await consumer.value
    }
}

actor ProjectionSamples {
    private var samples: [TokenMetricsSnapshot] = []
    func append(_ sample: TokenMetricsSnapshot) { samples.append(sample) }
    func last() -> TokenMetricsSnapshot? { samples.last }
    func count() -> Int { samples.count }
    func after(_ index: Int) -> [TokenMetricsSnapshot] { Array(samples.dropFirst(index)) }
}

actor DelayedUsage: ProviderTokenUsageSource {
    private var started = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var startWaiter: CheckedContinuation<Void, Never>?
    func monthlyTokenUsage(provider: String, at: Date) async throws -> ProviderTokenUsageSnapshot? {
        if !started {
            started = true
            await withCheckedContinuation { continuation = $0; startWaiter?.resume(); startWaiter = nil }
        }
        return .init(provider: provider, totalTokens: 100)
    }
    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiter = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}
