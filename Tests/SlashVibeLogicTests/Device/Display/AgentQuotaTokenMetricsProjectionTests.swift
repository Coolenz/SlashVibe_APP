import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite struct AgentQuotaTokenMetricsProjectionTests {
    private let codexOnly = AgentQuotaTokenMetricsProjection.runtimeConfiguration(
        runningProviders: [.codex]
    )

    @Test func claudeStatusLinePreservesAvailableWindowAndDoesNotInventMissingQuota() {
        let configuration = TokenWidgetConfiguration(
            first: .init(provider: .claude, usageKind: .account),
            second: .init(provider: .codex, usageKind: .account)
        )
        let snapshot = AgentQuotaSnapshot(
            agentId: AgentQuotaCoordinator.claudeCodeAgentID, observedAt: Date(),
            primary: AgentQuotaWindow(usedPercent: 85, windowMinutes: 300),
            secondary: AgentQuotaWindow(usedPercent: 4, windowMinutes: 10_080)
        )
        let fresh = AgentQuotaTokenMetricsProjection.project(
            .init([snapshot.agentId: snapshot]), configuration: configuration
        ).providers[0]
        #expect(fresh.expandedPrimaryValue == 15)
        #expect(fresh.expandedSecondaryValue == 96)
        #expect(fresh.health == .degraded)
        #expect(fresh.dataSource == "Claude account usage")
        var partial = snapshot
        partial.secondary = nil
        let unavailable = AgentQuotaTokenMetricsProjection.project(
            .init([partial.agentId: partial]), configuration: configuration
        ).providers[0]
        #expect(unavailable.health == .degraded)
        #expect(unavailable.expandedPrimaryValue == 15)
        #expect(unavailable.expandedSecondaryValue == -1)
        partial.primary = nil
        let missing = AgentQuotaTokenMetricsProjection.project(
            .init([partial.agentId: partial]), configuration: configuration
        ).providers[0]
        #expect(missing.health == .error)
        #expect(missing.isStale)
        #expect(missing.expandedPrimaryValue == -1)
        #expect(missing.expandedSecondaryValue == -1)
    }

    @Test func projectsClaudeStatusLineQuotaToAccountSlot() {
        let observedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let resetAt = observedAt.addingTimeInterval(3_600)
        let input = AgentQuotaSnapshotMap([
            AgentQuotaCoordinator.claudeCodeAgentID: AgentQuotaSnapshot(
                agentId: AgentQuotaCoordinator.claudeCodeAgentID,
                observedAt: observedAt,
                primary: AgentQuotaWindow(
                    usedPercent: 30,
                    windowMinutes: 300,
                    resetsAt: resetAt
                ),
                secondary: AgentQuotaWindow(usedPercent: 55, windowMinutes: 10_080)
            ),
        ])
        let configuration = TokenWidgetConfiguration(
            first: TokenWidgetSlot(provider: .claude, usageKind: .account),
            second: TokenWidgetSlot(provider: .claude, usageKind: .api)
        )

        let result = AgentQuotaTokenMetricsProjection.project(
            input,
            configuration: configuration
        )

        let metric = result.providers[0]
        #expect(metric.provider == .claudeCode)
        #expect(metric.billingKind == .fixed)
        #expect(metric.expandedPrimaryValue == 70)
        #expect(metric.expandedSecondaryValue == 45)
        #expect(metric.windowSeconds == 18_000)
        #expect(metric.resetAt == resetAt)
        #expect(metric.dataSource == "Claude account usage")
    }

    @Test func claudeAccountSlotWithoutSnapshotKeepsStructuredWindow() {
        let configuration = TokenWidgetConfiguration(
            first: TokenWidgetSlot(provider: .claude, usageKind: .account),
            second: TokenWidgetSlot(provider: .claude, usageKind: .api)
        )

        let result = AgentQuotaTokenMetricsProjection.project(
            AgentQuotaSnapshotMap.empty,
            configuration: configuration
        )

        let metric = result.providers[0]
        #expect(metric.billingKind == .fixed)
        #expect(metric.health == .error)
        #expect(metric.expandedPrimaryValue == -1)
        #expect(metric.expandedSecondaryValue == -1)
        // Structural 5h window retention: transient unavailability does not make the Screen fall back to a single-label row layout.
        #expect(metric.windowSeconds == 18_000)
        #expect(metric.dataSource == "Claude account usage")
    }

    /// An empty snapshot from the Claude quota source is an authoritative unavailable (deactivated, window expired, Desktop cache gone);
    /// the freshness cache must not substitute the last observation; the same-shaped input for Codex is kept and marked stale.
    @Test func streamDoesNotRetainClaudeQuotaWhenSourceReportsUnavailable() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let coordinator = AgentQuotaCoordinator(sources: [])
        await coordinator.ingest(AgentQuotaSnapshot(
            agentId: AgentQuotaCoordinator.claudeCodeAgentID,
            observedAt: observedAt,
            primary: AgentQuotaWindow(usedPercent: 42, windowMinutes: 300),
            secondary: AgentQuotaWindow(usedPercent: 18, windowMinutes: 10_080)
        ))
        let runtime = TokenWidgetRuntimeCoordinator()
        await runtime.update([.claude])
        let projection = AgentQuotaTokenMetricsProjection(
            coordinator: coordinator,
            runtime: runtime
        )
        let stream = await projection.makeTokenMetricsStream()

        let fresh = try #require(await nextMetric(
            from: stream,
            where: { !$0.isStale && $0.expandedPrimaryValue == 58 }
        ))
        #expect(fresh.expandedSecondaryValue == 82)

        await coordinator.ingest(AgentQuotaSnapshot(
            agentId: AgentQuotaCoordinator.claudeCodeAgentID,
            observedAt: observedAt.addingTimeInterval(60)
        ))
        let unavailable = try #require(await nextMetric(
            from: stream,
            where: { $0.billingKind == .fixed && $0.health == .error }
        ))
        #expect(unavailable.expandedPrimaryValue == -1)
        #expect(unavailable.expandedSecondaryValue == -1)
    }

    @Test func projectsCodexPrimaryAndSecondaryWindows() {
        let observedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let resetAt = observedAt.addingTimeInterval(1_200)
        let input = AgentQuotaSnapshotMap([
            AgentQuotaCoordinator.codexAgentID: AgentQuotaSnapshot(
                agentId: AgentQuotaCoordinator.codexAgentID,
                observedAt: observedAt,
                primary: AgentQuotaWindow(
                    usedPercent: 42.5,
                    windowMinutes: 300,
                    resetsAt: resetAt
                ),
                secondary: AgentQuotaWindow(usedPercent: 18, windowMinutes: 10_080),
                planType: "pro"
            ),
        ])

        let result = AgentQuotaTokenMetricsProjection.project(
            input,
            configuration: codexOnly,
            apiUsage: [
                "codex": ProviderTokenUsageSnapshot(
                    provider: "codex",
                    totalTokens: 1_234_567,
                    updatedAt: observedAt
                ),
            ]
        )

        #expect(result.providers.count == 2)
        #expect(result.selectedIndex == 0)
        let metric = result.providers[0]
        #expect(metric.provider == .codexApp)
        #expect(metric.billingKind == .fixed)
        #expect(metric.health == .healthy)
        #expect(metric.expandedPrimaryValue == 57.5)
        #expect(metric.expandedSecondaryValue == 82)
        #expect(metric.unit == "%")
        #expect(metric.windowSeconds == 18_000)
        #expect(metric.resetAt == resetAt)
        #expect(metric.updatedAt == observedAt)
        #expect(!metric.usesFallback)
        #expect(metric.dataSource == "Codex app-server")
        let apiMetric = result.providers[1]
        #expect(apiMetric.provider == .codexApp)
        #expect(apiMetric.billingKind == .token)
        #expect(apiMetric.expandedPrimaryValue == 1_234_567)
        #expect(apiMetric.unit == "TOK")
        #expect(apiMetric.dataSource == "Usage DB")
    }

    @Test func unavailableQuotaKeepsConfiguredSlotAndDoesNotInventFallback() {
        let input = AgentQuotaSnapshotMap([
            AgentQuotaCoordinator.codexAgentID: AgentQuotaSnapshot(
                agentId: AgentQuotaCoordinator.codexAgentID,
                observedAt: Date()
            ),
        ])

        let apiUsage = ProviderTokenUsageSnapshot(provider: "codex", totalTokens: 900_000)
        let result = AgentQuotaTokenMetricsProjection.project(
            input,
            configuration: codexOnly,
            apiUsage: ["codex": apiUsage]
        )
        #expect(result.providers.count == 2)
        #expect(result.providers[0].billingKind == .fixed)
        #expect(result.providers[0].health == .error)
        #expect(result.providers[0].expandedPrimaryValue == -1)
        #expect(result.providers[0].expandedSecondaryValue == -1)
        #expect(result.providers[0].windowSeconds == 18_000)
        #expect(result.providers[1].billingKind == .token)
        #expect(result.providers[1].expandedPrimaryValue == 900_000)
    }

    @Test func staleAPIUsageKeepsLastValueAndMarksMetricStale() {
        let observedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let usage = ProviderTokenUsageSnapshot(
            provider: "codex",
            totalTokens: 123_456,
            updatedAt: observedAt
        )
        let metric = AgentQuotaTokenMetricsProjection.project(
            AgentQuotaSnapshotMap(),
            configuration: codexOnly,
            apiUsage: ["codex": usage],
            staleAPIProviders: ["codex"]
        ).providers[1]

        #expect(metric.expandedPrimaryValue == 123_456)
        #expect(metric.updatedAt == observedAt)
        #expect(metric.isStale)
    }

    @Test func streamRetainsLastAccountQuotaWhenSourceBecomesUnavailable() async throws {
        let observedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let coordinator = AgentQuotaCoordinator(sources: [])
        await coordinator.ingest(AgentQuotaSnapshot(
            agentId: AgentQuotaCoordinator.codexAgentID,
            observedAt: observedAt,
            primary: AgentQuotaWindow(usedPercent: 42, windowMinutes: 300),
            secondary: AgentQuotaWindow(usedPercent: 18, windowMinutes: 10_080)
        ))
        let runtime = TokenWidgetRuntimeCoordinator()
        await runtime.update([.codex])
        let projection = AgentQuotaTokenMetricsProjection(
            coordinator: coordinator,
            runtime: runtime
        )
        let stream = await projection.makeTokenMetricsStream()

        let fresh = try #require(await nextMetric(
            from: stream,
            where: { !$0.isStale && $0.expandedPrimaryValue == 58 }
        ))
        #expect(fresh.updatedAt == observedAt)

        await coordinator.ingest(AgentQuotaSnapshot(
            agentId: AgentQuotaCoordinator.codexAgentID,
            observedAt: observedAt.addingTimeInterval(60)
        ))
        let stale = try #require(await nextMetric(
            from: stream,
            where: {
                $0.billingKind == .fixed &&
                $0.isStale &&
                $0.updatedAt == observedAt
            }
        ))
        #expect(stale.expandedPrimaryValue == 58)
        #expect(stale.expandedSecondaryValue == 82)
        #expect(stale.updatedAt == observedAt)
    }

    @Test func clampsInvalidPercentAndMarksHotUsage() {
        let input = AgentQuotaSnapshotMap([
            AgentQuotaCoordinator.codexAgentID: AgentQuotaSnapshot(
                agentId: AgentQuotaCoordinator.codexAgentID,
                observedAt: Date(),
                primary: AgentQuotaWindow(usedPercent: 140, windowMinutes: 300),
                secondary: AgentQuotaWindow(usedPercent: -.infinity)
            ),
        ])

        let metric = AgentQuotaTokenMetricsProjection.project(input, configuration: codexOnly).providers[0]
        #expect(metric.health == .degraded)
        #expect(metric.expandedPrimaryValue == 0)
        #expect(metric.expandedSecondaryValue == 100)
    }

    /// Codex window passes the truth through: the monthly plan's single primary window of 43200 minutes (30 days) converts to 2_592_000 seconds,
    /// far below the wire u32 limit, no overflow; when the source gives no window minutes it is nil, not 0.
    /// A nonexistent secondary window uses the negative placeholder "--", and must not be shown as 0% balance.
    @Test(arguments: [
        CodexWindowCase(
            usedPercent: 0, windowMinutes: 43_200, secondaryUsedPercent: nil,
            expectedWindowSeconds: 2_592_000, expectedPrimary: 100, expectedSecondary: -1),
        CodexWindowCase(
            usedPercent: 12.5, windowMinutes: nil, secondaryUsedPercent: 4,
            expectedWindowSeconds: nil, expectedPrimary: 87.5, expectedSecondary: 96),
    ])
    func projectsCodexWindowTruthfully(testCase: CodexWindowCase) {
        let input = AgentQuotaSnapshotMap([
            AgentQuotaCoordinator.codexAgentID: AgentQuotaSnapshot(
                agentId: AgentQuotaCoordinator.codexAgentID,
                observedAt: Date(),
                primary: AgentQuotaWindow(
                    usedPercent: testCase.usedPercent,
                    windowMinutes: testCase.windowMinutes),
                secondary: testCase.secondaryUsedPercent.map { AgentQuotaWindow(usedPercent: $0) }),
        ])

        let metric = AgentQuotaTokenMetricsProjection.project(input, configuration: codexOnly).providers[0]
        #expect(metric.billingKind == .fixed)
        #expect(metric.windowSeconds == testCase.expectedWindowSeconds)
        #expect(metric.expandedPrimaryValue == testCase.expectedPrimary)
        #expect(metric.expandedSecondaryValue == testCase.expectedSecondary)
    }

    @Test func configurableSlotsPreserveOrderAndProviderIdentity() {
        let configuration = TokenWidgetConfiguration(
            first: TokenWidgetSlot(provider: .claude, usageKind: .api),
            second: TokenWidgetSlot(provider: .claude, usageKind: .account)
        )
        let result = AgentQuotaTokenMetricsProjection.project(
            AgentQuotaSnapshotMap(),
            configuration: configuration,
            apiUsage: [
                "claude": ProviderTokenUsageSnapshot(provider: "claude", totalTokens: 12_345),
            ]
        )

        #expect(result.providers.count == 2)
        #expect(result.providers[0].provider == .claudeCode)
        #expect(result.providers[0].billingKind == .token)
        #expect(result.providers[0].expandedPrimaryValue == 12_345)
        #expect(result.providers[1].provider == .claudeCode)
        #expect(result.providers[1].billingKind == .fixed)
        #expect(result.providers[1].health == .error)
    }

    private func nextMetric(
        from stream: AsyncStream<TokenMetricsSnapshot>,
        where predicate: @escaping @Sendable (TokenProviderMetricSnapshot) -> Bool
    ) async -> TokenProviderMetricSnapshot? {
        await withTaskGroup(of: TokenProviderMetricSnapshot?.self) { group in
            group.addTask {
                for await snapshot in stream {
                    if let metric = snapshot.providers.first(where: predicate) {
                        return metric
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }
}

/// Codex window source data and expected expansion: rows differ only in source data; the assertion rule is the same.
struct CodexWindowCase: Sendable {
    let usedPercent: Double
    let windowMinutes: Int?
    let secondaryUsedPercent: Double?
    let expectedWindowSeconds: Int?
    let expectedPrimary: Double
    let expectedSecondary: Double
}
