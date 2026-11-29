import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Adapts host-side agent quota truth to the small, provider-oriented model
/// carried by HostLink. The quota model remains owned by Agent Monitoring;
/// this type is only the embedded-display projection boundary.
public struct AgentQuotaTokenMetricsProjection: TokenMetricsStreamSource {
    private static let firstTokenID: UInt64 = 0x746F_6B65_6E00_0001
    private static let secondTokenID: UInt64 = 0x746F_6B65_6E00_0002

    private let coordinator: AgentQuotaCoordinator
    private let apiUsageReader: (any ProviderTokenUsageSource)?
    private let runtime: TokenWidgetRuntimeCoordinator
    private let freshnessCache = TokenMetricFreshnessCache(
        retainingAgentIDs: Set(
            TokenWidgetProvider.allCases
                .filter(Self.retainsLastKnownQuota)
                .compactMap(Self.quotaAgentID)
        )
    )

    public init(
        coordinator: AgentQuotaCoordinator,
        apiUsageReader: (any ProviderTokenUsageSource)? = nil,
        runtime: TokenWidgetRuntimeCoordinator
    ) {
        self.coordinator = coordinator
        self.apiUsageReader = apiUsageReader
        self.runtime = runtime
    }

    public func makeTokenMetricsStream() async -> AsyncStream<TokenMetricsSnapshot> {
        let revision = TokenProjectionRevision()
        let upstream = await coordinator.makeSnapshotStream()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let quotaTask = Task {
                for await snapshots in upstream {
                    guard !Task.isCancelled else { break }
                    if let projected = await projectedSnapshot(from: snapshots, revision: revision) {
                        continuation.yield(projected)
                    }
                }
            }
            let refreshTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(60))
                    guard !Task.isCancelled else { break }
                    let snapshots = await coordinator.currentSnapshotMap()
                    if let projected = await projectedSnapshot(from: snapshots, revision: revision) {
                        continuation.yield(projected)
                    }
                }
            }
            let runtimeTask = Task {
                for await _ in await runtime.makeSnapshotStream() {
                    guard !Task.isCancelled else { break }
                    let snapshots = await coordinator.currentSnapshotMap()
                    if let projected = await projectedSnapshot(from: snapshots, revision: revision) {
                        continuation.yield(projected)
                    }
                }
            }
            continuation.onTermination = { _ in
                quotaTask.cancel()
                refreshTask.cancel()
                runtimeTask.cancel()
            }
        }
    }

    public static func project(
        _ snapshots: AgentQuotaSnapshotMap,
        configuration: TokenWidgetConfiguration,
        apiUsage: [String: ProviderTokenUsageSnapshot] = [:],
        staleQuotaAgents: Set<String> = [],
        staleAPIProviders: Set<String> = [],
        showsProviderIcons: Bool = true
    ) -> TokenMetricsSnapshot {
        let tokenIDs = [firstTokenID, secondTokenID]
        let metrics = zip(configuration.slots, tokenIDs).map { slot, tokenID in
            let quotaAgentID = quotaAgentID(for: slot.provider)
            var projected = metric(
                for: slot,
                tokenID: tokenID,
                quotaSnapshots: snapshots,
                quotaIsStale: quotaAgentID.map { staleQuotaAgents.contains($0) } ?? false,
                apiUsage: apiUsage[slot.provider.usageProviderKey],
                apiUsageIsStale: staleAPIProviders.contains(
                    slot.provider.usageProviderKey
                )
            )
            projected.showsProviderIcon = showsProviderIcons
            return projected
        }
        return TokenMetricsSnapshot(
            providers: metrics,
            selectedIndex: 0
        )
    }

    /// Token widget provider → AgentQuota agentId lookup table (codex = app-server IPC,
    /// claude = statusLine / Desktop cache); nil = that provider has no host-side
    /// quota link, and the account slot is presented to the user as unavailable.
    private static func quotaAgentID(for provider: TokenWidgetProvider) -> String? {
        switch provider {
        case .codex: return AgentQuotaCoordinator.codexAgentID
        case .claude: return AgentQuotaCoordinator.claudeCodeAgentID
        }
    }

    /// Source label of the quota link (including when the current snapshot is unavailable — the label describes the pipeline, not the data state,
    /// and shares the same semantics as the Codex unavailable branch keeping "Codex app-server").
    private static func quotaDataSource(for provider: TokenWidgetProvider) -> String {
        switch provider {
        case .codex: return "Codex app-server"
        case .claude: return "Claude account usage"
        }
    }

    /// Whether the previous observation can be reused and marked stale when the source emits a windowless snapshot: the Codex app-server's empty snapshot
    /// is an IPC gap; the Claude quota source's empty snapshot is an authoritative unavailable (disabled, window expired,
    /// confirmed organization switch, or explicitly empty window) and must not be overwritten by an old observation.
    private static func retainsLastKnownQuota(for provider: TokenWidgetProvider) -> Bool {
        switch provider {
        case .codex: return true
        case .claude: return false
        }
    }

    private static func normalizedPercent(_ value: Double) -> Double {
        min(100, max(0, value.isFinite ? value : 0))
    }

    public static func runtimeConfiguration(
        runningProviders: Set<TokenWidgetProvider>
    ) -> TokenWidgetConfiguration {
        let running = TokenWidgetProvider.allCases.filter(runningProviders.contains)
        if running.count == 1, let provider = running.first {
            return .init(
                first: .init(provider: provider, usageKind: .account),
                second: .init(provider: provider, usageKind: .api)
            )
        }
        let kind: TokenWidgetUsageKind = running.isEmpty ? .api : .account
        return .init(
            first: .init(provider: .codex, usageKind: kind),
            second: .init(provider: .claude, usageKind: kind)
        )
    }

    private func projectedSnapshot(
        from snapshots: AgentQuotaSnapshotMap, revision: TokenProjectionRevision
    ) async -> TokenMetricsSnapshot? {
        let generation = await revision.begin()
        // Do not project when runtime state is unobserved (nil): an empty set and "never probed" differ in meaning — the former is an
        // explicit "no agent running", and the latter is waiting for the first-beat probe.
        guard let observedRunningProviders = await runtime.snapshot() else { return nil }
        let configured = Self.runtimeConfiguration(runningProviders: observedRunningProviders)
        let (effectiveSnapshots, staleQuotaAgents) =
            await freshnessCache.retainQuotas(snapshots)
        var usageByProvider: [String: ProviderTokenUsageSnapshot] = [:]
        var staleProviders: Set<String> = []
        if let apiUsageReader {
            let providers = Set(
                configured.slots
                    .filter { $0.usageKind == .api }
                    .map(\.provider.usageProviderKey)
            )
            for provider in providers {
                if let usage = try? await apiUsageReader.monthlyTokenUsage(
                    provider: provider,
                    at: Date()
                ) {
                    guard await revision.isCurrent(generation), !Task.isCancelled else { return nil }
                    usageByProvider[provider] = usage
                    await freshnessCache.storeUsage(usage, for: provider)
                } else if let retained = await freshnessCache.usage(for: provider) {
                    usageByProvider[provider] = retained
                    staleProviders.insert(provider)
                }
            }
        }
        if await runtime.snapshot() != observedRunningProviders { return nil }
        guard await revision.isCurrent(generation), !Task.isCancelled else { return nil }
        return Self.project(
            effectiveSnapshots,
            configuration: configured,
            apiUsage: usageByProvider,
            staleQuotaAgents: staleQuotaAgents,
            staleAPIProviders: staleProviders,
            showsProviderIcons: !observedRunningProviders.isEmpty
        )
    }

    private static func metric(
        for slot: TokenWidgetSlot,
        tokenID: UInt64,
        quotaSnapshots: AgentQuotaSnapshotMap,
        quotaIsStale: Bool,
        apiUsage: ProviderTokenUsageSnapshot?,
        apiUsageIsStale: Bool
    ) -> TokenProviderMetricSnapshot {
        switch slot.usageKind {
        case .account:
            return accountMetric(
                for: slot.provider,
                tokenID: tokenID,
                snapshots: quotaSnapshots,
                isStale: quotaIsStale
            )
        case .api:
            return apiMetric(
                for: slot.provider,
                tokenID: tokenID,
                usage: apiUsage,
                isStale: apiUsageIsStale
            )
        }
    }

    private static func accountMetric(
        for provider: TokenWidgetProvider,
        tokenID: UInt64,
        snapshots: AgentQuotaSnapshotMap,
        isStale: Bool
    ) -> TokenProviderMetricSnapshot {
        let snapshot = quotaAgentID(for: provider).flatMap { snapshots[$0] }
        guard let snapshot, snapshot.primary != nil || snapshot.secondary != nil else {
            return unavailableMetric(
                tokenID: tokenID,
                provider: provider,
                // Keep the account quota's semantic kind when the current snapshot is unavailable, so the Screen does not fall back to
                // the single-label row layout.
                billingKind: .fixed,
                unit: "%",
                dataSource: snapshot == nil && quotaAgentID(for: provider) == nil
                    ? "Unavailable"
                    : quotaDataSource(for: provider)
            )
        }
        let primary = snapshot.primary
        let primaryUsedPercent = primary.map { normalizedPercent($0.usedPercent) }
        let secondaryUsedPercent = snapshot.secondary.map { normalizedPercent($0.usedPercent) }
        // The source field usedPercent means percentage used; the 5H / 7D values on the screen
        // are defined as remaining balance, so the projection boundary does the 100-used semantic conversion exactly once, here.
        let primaryRemainingPercent = primaryUsedPercent.map { 100 - $0 } ?? -1
        // A missing secondary window follows the Screen's negative-value "--" contract and cannot be encoded as a real 0% balance.
        let secondaryRemainingPercent = secondaryUsedPercent.map { 100 - $0 } ?? -1
        let availableRemainingPercent = primaryUsedPercent.map { 100 - $0 } ?? secondaryRemainingPercent
        let windowSeconds: Int?
        if let primary {
            windowSeconds = primary.windowMinutes.map { max(0, $0) * 60 }
        } else {
            // Claude's 5H / 7D labels are chosen by structure fields; a missing 5H reading still keeps the two-window layout.
            windowSeconds = provider == .claude ? 5 * 60 * 60 : nil
        }
        return TokenProviderMetricSnapshot(
            tokenID: tokenID,
            provider: provider.agentProvider,
            name: provider.rawValue.capitalized,
            // Screen presentation maps subscription metrics with a 5h primary
            // window and a 7d secondary window to the compact quota row.
            billingKind: .fixed,
            health: availableRemainingPercent <= 30 ? .degraded : .healthy,
            collapsedValue: primaryRemainingPercent,
            expandedPrimaryValue: primaryRemainingPercent,
            expandedSecondaryValue: secondaryRemainingPercent,
            unit: "%",
            resetAt: primary?.resetsAt,
            // When there is a primary window only the source duration is passed through, and the Codex monthly plan must not be changed to 5H.
            windowSeconds: windowSeconds,
            updatedAt: snapshot.observedAt,
            isStale: isStale,
            usesFallback: false,
            dataSource: quotaDataSource(for: provider)
        )
    }

    private static func apiMetric(
        for provider: TokenWidgetProvider,
        tokenID: UInt64,
        usage: ProviderTokenUsageSnapshot?,
        isStale: Bool
    ) -> TokenProviderMetricSnapshot {
        guard let usage else {
            return unavailableMetric(
                tokenID: tokenID,
                provider: provider,
                billingKind: .token,
                unit: "TOK",
                dataSource: "Usage DB"
            )
        }
        let total = Double(usage.totalTokens)
        return TokenProviderMetricSnapshot(
            tokenID: tokenID,
            provider: provider.agentProvider,
            name: provider.rawValue.capitalized,
            billingKind: .token,
            health: .healthy,
            collapsedValue: total,
            expandedPrimaryValue: total,
            expandedSecondaryValue: 0,
            unit: "TOK",
            updatedAt: usage.updatedAt,
            isStale: isStale,
            usesFallback: false,
            dataSource: "Usage DB"
        )
    }

    private static func unavailableMetric(
        tokenID: UInt64,
        provider: TokenWidgetProvider,
        billingKind: TokenBillingKind,
        unit: String,
        dataSource: String
    ) -> TokenProviderMetricSnapshot {
        // The window seconds of an error row are a layout structure signal (the Screen's structured quota row needs the window field
        // to avoid falling back to the single-label row layout) and do not represent any window observation; unavailability is expressed by health,
        // and the placeholder value is not treated as a real quota.
        let windowSeconds: Int? = billingKind == .fixed && quotaAgentID(for: provider) != nil
            ? 5 * 60 * 60
            : nil
        // The Screen's numeric format contract uses a negative value for "--", and a missing quota cannot be encoded as a real 0%;
        // token metering rows have no such semantics and stay 0.
        let unavailableValue: Double = billingKind == .fixed ? -1 : 0
        return TokenProviderMetricSnapshot(
            tokenID: tokenID,
            provider: provider.agentProvider,
            name: provider.rawValue.capitalized,
            billingKind: billingKind,
            health: .error,
            collapsedValue: unavailableValue,
            expandedPrimaryValue: unavailableValue,
            expandedSecondaryValue: unavailableValue,
            unit: unit,
            windowSeconds: windowSeconds,
            isStale: true,
            usesFallback: false,
            dataSource: dataSource
        )
    }
}

private actor TokenMetricFreshnessCache {
    private let retainingAgentIDs: Set<String>
    private var quotas: [String: AgentQuotaSnapshot] = [:]
    private var usageByProvider: [String: ProviderTokenUsageSnapshot] = [:]

    init(retainingAgentIDs: Set<String>) {
        self.retainingAgentIDs = retainingAgentIDs
    }

    func retainQuotas(
        _ snapshots: AgentQuotaSnapshotMap
    ) -> (AgentQuotaSnapshotMap, Set<String>) {
        var effective = snapshots
        var staleAgents: Set<String> = []
        for (agentID, snapshot) in snapshots.byAgent where retainingAgentIDs.contains(agentID) {
            if snapshot.primary != nil {
                quotas[agentID] = snapshot
            } else if let retained = quotas[agentID] {
                effective.byAgent[agentID] = retained
                staleAgents.insert(agentID)
            }
        }
        return (effective, staleAgents)
    }

    func storeUsage(_ usage: ProviderTokenUsageSnapshot, for provider: String) {
        usageByProvider[provider] = usage
    }

    func usage(for provider: String) -> ProviderTokenUsageSnapshot? {
        usageByProvider[provider]
    }
}

private actor TokenProjectionRevision {
    private var generation: UInt64 = 0
    func begin() -> UInt64 { generation &+= 1; return generation }
    func isCurrent(_ value: UInt64) -> Bool { value == generation }
}
