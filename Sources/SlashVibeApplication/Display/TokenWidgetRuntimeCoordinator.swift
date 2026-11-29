import Foundation

public actor TokenWidgetRuntimeCoordinator {
    public typealias ReachabilityProbe = @Sendable (Set<TokenWidgetProvider>, Bool) async -> Set<TokenWidgetProvider>

    private var runningProviders: Set<TokenWidgetProvider>?
    private var enabledProviders: Set<TokenWidgetProvider>
    private var consentGeneration: UInt64 = 0
    private var probeGeneration: UInt64 = 0
    private let probe: ReachabilityProbe?
    private let diagnostic: @Sendable (String, [String: String]) -> Void
    private var continuations: [UUID: AsyncStream<Set<TokenWidgetProvider>>.Continuation] = [:]

    public init(
        enabledProviders: Set<TokenWidgetProvider> = Set(TokenWidgetProvider.allCases),
        probe: ReachabilityProbe? = nil,
        diagnostic: @escaping @Sendable (String, [String: String]) -> Void = { _, _ in }
    ) {
        self.enabledProviders = enabledProviders
        self.probe = probe
        self.diagnostic = diagnostic
    }

    public func snapshot() -> Set<TokenWidgetProvider>? { runningProviders }

    public func applyConsent(_ providers: Set<TokenWidgetProvider>) {
        if providers != enabledProviders {
            consentGeneration &+= 1
            enabledProviders = providers
            if let runningProviders { update(runningProviders) }
        }
        if providers.isEmpty { update([]) }
    }

    public func refresh(forceRefresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        guard !enabledProviders.isEmpty else { update([]); return }
        guard let probe else { return }
        let generation = consentGeneration
        probeGeneration &+= 1
        let observationGeneration = probeGeneration
        let observed = await probe(enabledProviders, forceRefresh)
        guard !Task.isCancelled, generation == consentGeneration,
              observationGeneration == probeGeneration else { return }
        update(observed)
    }

    public func update(_ providers: Set<TokenWidgetProvider>) {
        let providers = providers.intersection(enabledProviders)
        guard providers != runningProviders else { return }
        runningProviders = providers
        diagnostic("widgets.runtime", ["running": providers.map(\.rawValue).sorted().joined(separator: ","),
            "enabled": enabledProviders.map(\.rawValue).sorted().joined(separator: ",")])
        for continuation in continuations.values {
            continuation.yield(providers)
        }
    }

    public func makeSnapshotStream() -> AsyncStream<Set<TokenWidgetProvider>> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            continuations[id] = continuation
            if let runningProviders { continuation.yield(runningProviders) }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }
}
