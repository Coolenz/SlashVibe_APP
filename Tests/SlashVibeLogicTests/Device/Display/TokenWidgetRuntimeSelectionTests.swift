import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite struct TokenWidgetRuntimeSelectionTests {
    @Test func unobservedRuntimeIsNotTreatedAsBothStopped() async {
        let runtime = TokenWidgetRuntimeCoordinator()
        #expect(await runtime.snapshot() == nil)
        let updates = await runtime.makeSnapshotStream()
        await runtime.update([])
        var iterator = updates.makeAsyncIterator()
        #expect(await iterator.next() == [])
        #expect(await runtime.snapshot() == [])
    }

    @Test(arguments: [
        Set<TokenWidgetProvider>(), [.codex], [.claude], [.codex, .claude],
    ])
    func selectsSlotsFromRunningProviders(_ running: Set<TokenWidgetProvider>) {
        let configuration = AgentQuotaTokenMetricsProjection.runtimeConfiguration(runningProviders: running)
        let usage = [
            "codex": ProviderTokenUsageSnapshot(provider: "codex", totalTokens: 100),
            "claude": ProviderTokenUsageSnapshot(provider: "claude", totalTokens: 200),
        ]
        let result = AgentQuotaTokenMetricsProjection.project(
            .init(), configuration: configuration, apiUsage: usage
        )
        #expect(result.providers.count == 2)
        #expect(result.providers[0].tokenID != result.providers[1].tokenID)
        if running.count == 1 {
            let provider = running.first!
            #expect(result.providers[0].provider == provider.agentProvider)
            #expect(result.providers[0].billingKind == .fixed)
            #expect(result.providers[1].provider == provider.agentProvider)
            #expect(result.providers[1].billingKind == .token)
            #expect(result.providers[1].expandedPrimaryValue == (provider == .claude ? 200 : 100))
        } else {
            #expect(result.providers.map(\.provider) == [.codexApp, .claudeCode])
            #expect(result.providers.allSatisfy { $0.billingKind == (running.isEmpty ? .token : .fixed) })
            if running.isEmpty {
                #expect(result.providers.map(\.expandedPrimaryValue) == [100, 200])
            }
        }
    }
}
