import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

/// Everything one agent registers with the monitoring runtime: its data plane (design/data-plane.md "Data-plane bundle"), its
/// quota side channel, its token usage reader and its reads on the tick engine (design/read-layer.md "Resident read ledger").
///
/// `make(product:in:)` is an exhaustive switch over `AgentProduct`. Composition builds the runtime's lists from
/// `AgentProduct.allCases` through it, so an agent without a branch does not compile.
struct AgentRegistration {
    let product: AgentProduct
    let plane: ProviderDataPlane
    let residentReads: [AgentResidentRead]
    /// Whether an agent program of this agent runs right now, for the token widgets of the device screen (design/system.md "The two
    /// top slots"). `forceRefresh` probes even within the round's memo, which a consent change needs.
    let agentProgramRunning: @Sendable (_ forceRefresh: Bool) async -> Bool
    /// The quota side channel, started and stopped with the plane; nil when the agent has none.
    let quotaSource: (any AgentQuotaSource)?
    /// The reader that counts the agent's token usage; nil when the agent contributes none.
    let usageProvider: UsageProvider?

    @MainActor
    static func make(product: AgentProduct, in context: AgentRegistrationContext) -> AgentRegistration {
        switch product {
        case .claudeCode: ClaudeComposition.makeRegistration(context)
        case .codex: CodexComposition.makeRegistration(context)
        case .openCode: OpenCodeComposition.makeRegistration(context)
        case .grokBot: GrokBotComposition.makeRegistration(context)
        }
    }
}

/// One read an agent keeps on the tick engine: the id and cadence of its row in the resident read ledger.
struct AgentResidentRead: Sendable {
    let id: String
    let interval: TimeInterval
    let operation: @Sendable () async -> Void

    init(id: String, interval: TimeInterval, operation: @escaping @Sendable () async -> Void) {
        self.id = id
        self.interval = interval
        self.operation = operation
    }
}

/// The shared parts an agent's registration is wired into, and the agent resources that more than one agent or a shared
/// mechanism reads.
@MainActor
struct AgentRegistrationContext {
    let tickEngine: AgentReadTickEngine
    /// Every persisted ingress attaches its observation stream to the coordinator.
    let coordinator: AgentMonitorCoordinator
    /// Decides the planes of read-only agents through `ProviderDataPlane.readOnlySwitch`.
    let hookIntegration: HookIntegrationStore
    /// Claude's GUI store roots; the jump executor and the viewed outlet read them too.
    let claudeGuiSessionStores: [(name: String, owner: ClaudeGUISessionStoreOwner)]
    /// Where Claude Code keeps its state, and what its registration asks the OS about its processes.
    let claude: ClaudeComposition.Inputs
    /// OpenCode's TUI holder records; the jump executor reads them too.
    let openCodeViewerRegistry: OpenCodeViewerRegistry
    /// The outbound write-back chain: the bridge ingress and every agent's native write-back lane route through it.
    let routeRuntime: AgentWritebackCoordinator
    let codexIpcReplyClient: CodexIPCReplyClient
}

extension AgentProduct {

    /// The hook install spec (design/data-plane.md "Hook lane declarations"); nil for an agent without hooks.
    var hookSpec: HookInstaller.ProviderSpec? {
        switch self {
        case .codex:
            return .init(
                provider: HookIntegrationStore.Provider.codex.rawValue,
                configPath: AgentMonitorPaths.codexHooksURL().path,
                socketPath: AgentMonitorPaths.codexCLISocketURL().path,
                managedEvents: HookConfigInstaller.codexManagedEvents,
                format: .grouped,
                featureFlagPath: AgentMonitorPaths.codexConfigURL().path,
                managesHookTrust: true
            )
        case .claudeCode:
            return .init(
                provider: HookIntegrationStore.Provider.claudeCode.rawValue,
                configPath: AgentMonitorPaths.claudeUserSettingsURL().path,
                socketPath: AgentMonitorPaths.claudeCodeSocketURL().path,
                managedEvents: HookConfigInstaller.claudeManagedEvents,
                format: .grouped,
                statusLineSocketPath: AgentMonitorPaths.claudeStatusLineSocketURL().path
            )
        case .openCode:
            return .init(
                provider: HookIntegrationStore.Provider.openCode.rawValue,
                configPath: AgentMonitorPaths.openCodePluginDirectoryURL().path,
                socketPath: AgentMonitorPaths.openCodeSocketURL().path,
                managedEvents: [],
                format: .pluginFiles,
                pluginFiles: OpenCodePluginTemplates.files,
                pluginMarker: OpenCodePluginTemplates.marker,
                pluginSubstitutions: [
                    OpenCodePluginTemplates.viewersDirectoryPlaceholder:
                        AgentMonitorPaths.openCodeViewersDirectoryURL().path,
                ]
            )
        case .grokBot:
            return nil
        }
    }

    /// The hook lane: the adapter, the yield rule and the pairings (design/data-plane.md "Hook lane declarations");
    /// nil for an agent without hooks.
    var hookLane: HookLaneConfiguration? {
        switch self {
        case .claudeCode:
            // Claude declares no yield rule (design/reduction.md "Hook lane yielding").
            return HookLaneConfiguration(
                adapter: ClaudeObservationAdapter.self,
                pairingMechanisms: [.toolPermission, .elicitationBatch]
            )
        case .codex:
            // For Codex yield semantics see design/reduction.md "Hook lane yielding".
            return HookLaneConfiguration(
                adapter: CodexObservationAdapter.self,
                policy: HookLanePolicy(approvalYield: [
                    .gui: .always, .unknown: .always, .cli: .autoDecidedOnly
                ]),
                pairingMechanisms: [.toolPermission]
            )
        case .openCode:
            // OpenCode does not yield (whichever side answers first wins); approval frames carry their own tool-call id,
            // so no cross-frame pairing is needed.
            return HookLaneConfiguration(
                adapter: OpenCodeObservationAdapter.self,
                pairingMechanisms: []
            )
        case .grokBot:
            return nil
        }
    }
}
