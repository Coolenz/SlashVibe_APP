import AppKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SlashVibeDeviceProtocols

/// The shared part of the Agent monitoring assembly: the objects every agent's plane is wired into, and the registrations of
/// all agents. What belongs to one agent is created in that agent's branch of `AgentRegistration.make`.
@MainActor
enum AgentMonitorComposition {

    /// What the assembly takes from the machine it runs on. The product's are the defaults. An integration test passes a
    /// sandbox's (`Tests/SlashVibeTests/AgentMonitor/Integration/HookLaneScenario`): sockets of its own, an installer that knows
    /// no provider, a jump port that starts no app, and Claude's state in directories of its own.
    struct Inputs {
        /// The agents registered with the runtime: their planes, quota sources, usage providers and reads.
        var products: [AgentProduct] = AgentProduct.allCases
        /// The socket each agent's hooks are delivered to. The transport opens a listener per entry, whichever agents are
        /// registered: a hook's frame is taken in before anything is made of it.
        var hookSockets: [AgentProduct: URL] = Dictionary(uniqueKeysWithValues: AgentProduct.allCases.compactMap { product in
            AgentMonitorPaths.hookSocketURL(for: product).map { (product, $0) }
        })
        /// The socket of the Codex desktop app's IPC router, which the write-back chain answers through.
        var codexIpcSocketPath = AgentMonitorPaths.codexIpcSocketURL().path
        /// Opens a session's jump anchor. nil is the product's executor, which starts the agent's app.
        var jumpPort: (any JumpAnchorExecutionPort)? = nil
        /// When a process started (design/perception.md "Zombie-turn check"): the coordinator asks it of a session's host process.
        var processLaunchTime: @Sendable (Int32) -> ProcessLaunchTimeQuery = { ProcessStartTime.query($0) }
        /// The providers the installer knows. nil is every registered agent that has hooks, the installer's own spec of each
        /// (`AgentProduct.hookSpec`); an empty list installs nothing and checks nothing.
        var hookProviders: [HookInstaller.ProviderSpec]? = nil
        /// Where the hook relay is deployed to, and where the install is recorded.
        var hookRelayDestinationURL = AgentMonitorPaths.hookRelayURL()
        var hookManifestURL = AgentMonitorPaths.hookManifestURL()
        /// The preferences the monitoring switches are read from.
        var defaults: UserDefaults = AppPreferenceStore.current
        /// Where Claude Code keeps its state, and what its registration asks the OS about its processes.
        var claude = ClaudeComposition.Inputs()
    }

    struct Result {
        let coordinator: AgentMonitorCoordinator
        let ingress: AgentMonitorBridgeIngress
        let transport: HookTransport
        let completionAdapter: CompletionNotificationAdapter
        let hookIntegration: HookIntegrationStore
        let hookInstaller: HookInstaller
        let quotaCoordinator: AgentQuotaCoordinator
        let sessionViewedOutlet: SessionViewedFanout
        let readTickEngine: AgentReadTickEngine
        let tokenWidgetRuntime: TokenWidgetRuntimeCoordinator
        let tokenMetrics: AgentQuotaTokenMetricsProjection
        let sessionTokenUsageTracker: SessionTokenUsageTracker
        let registrations: [AgentRegistration]
        /// Read by the display layer: the Island's jump target and the host conversation scroll.
        let jumpExecutor: any JumpAnchorExecutionPort
        let claudeGuiSessionID: @Sendable (String) async -> String?
        let claudeScroll: ClaudeConversationScrollAdapter
    }

    /// One recipe for the product and for the integration tests: the product passes the machine's inputs, a test a sandbox's.
    static func make(
        inputs: Inputs = Inputs(),
        providerTokenUsageReader: any ProviderTokenUsageSource,
        usageStatsStore: any UsageStatsStore
    ) -> Result {
        // Assembly order of the hook ingress chain and the outbound writeback chain (avoids circular dependencies):
        // HookTransport → AgentWritebackCoordinator(transport + IPC client) → AgentMonitorBridgeIngress(routeRuntime)
        //   → CompletionNotificationAdapter / JumpAnchorExecutor → Coordinator(routeRuntime ports) → ingress.attach(coordinator) + ingress.attach(transport)
        //   → IPC lane ingress(routeRuntime, IPC client) attach(coordinator)
        //   → transport.activate(). attach/activate are actor methods; `AgentMonitoringRuntime` awaits them after onboarding completes.
        let agentMonitorTransport = HookTransport(sockets: inputs.hookSockets)
        let codexIpcReplyClient = CodexIPCReplyClient(socketPath: inputs.codexIpcSocketPath)
        let agentMonitorRouteRuntime = AgentWritebackCoordinator(
            transport: agentMonitorTransport,
            codexIpc: codexIpcReplyClient,
            codexApprovals: codexIpcReplyClient
        )
        // One lane per agent that has hooks; the bridge rejects a frame of an agent without one.
        let lanes = Dictionary(uniqueKeysWithValues: AgentProduct.allCases.compactMap { product in
            product.hookLane.map { (product, $0) }
        })
        let agentMonitorIngress = AgentMonitorBridgeIngress(
            routeRuntime: agentMonitorRouteRuntime,
            lanes: lanes,
            // Sender-process calibration corpus: one lineage line per frame (design/reduction.md "Sender process
            // ancestor chain"); exporting a window with `log show` gives the calibration corpus.
            ancestryLog: { provider, frameID, ancestry in
                SlashVibeLog.log(
                    "hookLane.ancestry provider=\(provider) frame=\(frameID) "
                        + "peerPID=\(ancestry.chain.first?.pid ?? 0) chain=\(ancestry)",
                    category: .agent,
                    level: .debug
                )
            }
        )
        let completionAdapter = CompletionNotificationAdapter()

        // Claude GUI session store source: the userData root forks by subscription form (official `Claude` /
        // custom-3p `Claude-3p` / dev variant; see the candidate roots in
        // `AgentMonitorPaths.claudeGuiSessionStoreDirectoryURLs`), one
        // owner per candidate root — the shared read surface for the jump executor (cliSessionId → GUI sessionId reverse lookup), persistent ingress
        // (ingress / reverse-derived anchors), and liveness evidence (consumers read the snapshot port,
        // not the disk directly), created early.
        let claudeGuiSessionStores: [(name: String, owner: ClaudeGUISessionStoreOwner)] =
            inputs.claude.guiSessionStoreDirectories.map { url in
                (name: url.deletingLastPathComponent().lastPathComponent,
                 owner: ClaudeGUISessionStoreOwner(
                    directoryURL: url, projectsRootURL: inputs.claude.projectsDirectory))
            }
        let claudeGuiSessionStoreOwners = claudeGuiSessionStores.map(\.owner)
        let claudeScroll = ClaudeConversationScrollAdapter()
        let claudeGuiSessionID: @Sendable (String) async -> String? = { [claudeGuiSessionStoreOwners, claudeScroll] cliSessionID in
            // A session record exists only in the store of the subscription form that created it; the first hit in candidate-root order wins.
            for owner in claudeGuiSessionStoreOwners {
                if let sessionID = await owner.guiFireSessionID(forCliSessionID: cliSessionID) {
                    await claudeScroll.bind(cliSessionID: cliSessionID, guiSessionID: sessionID)
                    return sessionID
                }
            }
            return nil
        }
        // OpenCode TUI holder records: jump (anchor and TUI selection), persisted discovery, and holder evidence share one read surface;
        // jump reads only holder records and goes through the session store.
        let openCodeViewerRegistry = OpenCodeViewerRegistry()
        // The product's jump executor resolves the anchor against the GUI stores and the TUI holder records, then starts the agent's app.
        let jumpExecutor: any JumpAnchorExecutionPort = inputs.jumpPort ?? JumpAnchorExecutor.makeProduction(
            claudeGuiSessionIdResolver: claudeGuiSessionID,
            openCodeTuiResolver: { [openCodeViewerRegistry] sessionID in
                await openCodeViewerRegistry.jumpTarget(sessionID: sessionID)
            }
        )
        let agentMonitorCoordinator = AgentMonitorCoordinator(
            drainPort: agentMonitorRouteRuntime,
            completionPort: completionAdapter,
            writebackPort: agentMonitorRouteRuntime,
            jumpPort: jumpExecutor,
            processLaunchTime: inputs.processLaunchTime
        )

        let agentReadTickEngine = AgentReadTickEngine()

        // Hook install orchestration (`HookConfigInstaller` / `RelayBinaryDeployer` / `HookManifestJournal` / `HookHealthInspector`,
        // orchestration order: deploy relay → install per-provider config → manifest → startup health.
        // Every agent that has hooks installs through its `hookSpec`; the self-check and the health patrol know no other agent.
        let hookInstaller = HookInstaller(
            relayBundledURL: Self.resolvedRelayBundledURL(),
            relayDestinationURL: inputs.hookRelayDestinationURL,
            manifestURL: inputs.hookManifestURL,
            providers: inputs.hookProviders ?? inputs.products.compactMap(\.hookSpec),
            slashvibeVersion: Self.appVersion()
        )
        let hookIntegration = HookIntegrationStore(defaults: inputs.defaults, installer: hookInstaller)

        let context = AgentRegistrationContext(
            tickEngine: agentReadTickEngine,
            coordinator: agentMonitorCoordinator,
            hookIntegration: hookIntegration,
            claudeGuiSessionStores: claudeGuiSessionStores,
            claude: inputs.claude,
            openCodeViewerRegistry: openCodeViewerRegistry,
            routeRuntime: agentMonitorRouteRuntime,
            codexIpcReplyClient: codexIpcReplyClient
        )
        let registrations = inputs.products.map { AgentRegistration.make(product: $0, in: context) }

        // Run signals for the device's two top slots (design/system.md "The two top slots"): an agent program that is running shows
        // its provider, read from the agent's own reachability probe. Registered first in the 3s group, before the agents' reads.
        let tokenWidgetRuntime = TokenWidgetRuntimeCoordinator(enabledProviders: [], probe: { enabled, forceRefresh in
            var providers: Set<TokenWidgetProvider> = []
            for registration in registrations {
                guard let provider = Self.tokenWidgetProvider(for: registration.product),
                      enabled.contains(provider),
                      await registration.agentProgramRunning(forceRefresh) else { continue }
                providers.insert(provider)
            }
            return providers
        })
        agentReadTickEngine.register(id: "token-widgets.runtime", interval: 3) {
            await tokenWidgetRuntime.refresh()
        }
        // The agents' reads go in agent order. Within an agent each lists its tails first and its liveness probe after them, so the
        // engine's phase offsets keep a tail ahead of the probe that reads what the tail delivered.
        for registration in registrations {
            for read in registration.residentReads {
                agentReadTickEngine.register(id: read.id, interval: read.interval) {
                    await read.operation()
                }
            }
        }

        let agentQuotaCoordinator = AgentQuotaCoordinator(
            sources: registrations.compactMap(\.quotaSource))
        let sessionViewedOutlet = SessionViewedFanout(
            viewedSources: registrations.flatMap(\.plane.viewedSources).map { $0 as any SessionViewedSource }
        )
        let tokenMetrics = AgentQuotaTokenMetricsProjection(
            coordinator: agentQuotaCoordinator,
            apiUsageReader: providerTokenUsageReader,
            runtime: tokenWidgetRuntime
        )
        let sessionTokenUsageTracker = SessionTokenUsageTracker(
            providers: registrations.compactMap(\.usageProvider),
            store: usageStatsStore
        )

        return Result(
            coordinator: agentMonitorCoordinator,
            ingress: agentMonitorIngress,
            transport: agentMonitorTransport,
            completionAdapter: completionAdapter,
            hookIntegration: hookIntegration,
            hookInstaller: hookInstaller,
            quotaCoordinator: agentQuotaCoordinator,
            sessionViewedOutlet: sessionViewedOutlet,
            readTickEngine: agentReadTickEngine,
            tokenWidgetRuntime: tokenWidgetRuntime,
            tokenMetrics: tokenMetrics,
            sessionTokenUsageTracker: sessionTokenUsageTracker,
            registrations: registrations,
            jumpExecutor: jumpExecutor,
            claudeGuiSessionID: claudeGuiSessionID,
            claudeScroll: claudeScroll
        )
    }

    /// The agents the two top slots can show.
    nonisolated private static func tokenWidgetProvider(for product: AgentProduct) -> TokenWidgetProvider? {
        switch product {
        case .claudeCode: .claude
        case .codex: .codex
        case .openCode, .grokBot: nil
        }
    }

    // MARK: - hook installer inputs

    /// In-bundle relay binary (`Helpers/agent-hook-bridge`, embedded by the CopyFiles phase).
    private static func resolvedRelayBundledURL() -> URL {
        if let url = Bundle.main.url(forResource: "agent-hook-bridge", withExtension: nil, subdirectory: "Helpers") {
            return url
        }
        if let resources = Bundle.main.resourceURL {
            return resources.appendingPathComponent("Helpers").appendingPathComponent("agent-hook-bridge")
        }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Helpers/agent-hook-bridge")
    }

    private static func appVersion() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }
}
