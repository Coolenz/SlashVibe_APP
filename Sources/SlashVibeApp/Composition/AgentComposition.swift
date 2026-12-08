import AppKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SlashVibeDeviceProtocols
import SlashVibeDeviceClient

@MainActor
enum AgentComposition {
    struct Result {
        let displayCoordinator: DisplayCoordinator
        /// The current device endpoint as the coordinator sees it: real device and simulated device are relayed through it.
        /// The assembly root connects the device-availability observer's endpoint stream here; that stream decides which endpoint it is.
        let deviceEndpoint: ActiveDeviceEndpoint
        let screenSettingsCoordinator: ScreenSettingsCoordinator
        let txPowerCoordinator: TXPowerCoordinator
        let wirelessHallCoordinator: WirelessHallCalibrationCoordinator
        let deviceInitializationCoordinator: DeviceInitializationCoordinator
        let deviceFirmwareWorkflowCoordinator: DeviceFirmwareWorkflowCoordinator
        let deviceFirmwareUpdateCoordinator: DeviceFirmwareUpdateCoordinator
        let screenFirmwareUpdateCoordinator: ScreenFirmwareUpdateCoordinator
        let screenFirmwareImageInspector: any ScreenFirmwareImageInspector
        let screenOTAControlHandler: ScreenFirmwareUpdateControlHandler
        let screenDebugControlHandler: ScreenDebugCoordinator
        let agentMonitorCoordinator: AgentMonitorCoordinator
        let agentMonitorIngress: AgentMonitorBridgeIngress
        let agentMonitorTransport: HookTransport
        let codexIpcReplyClient: CodexIPCReplyClient
        let codexIpcRouteIngress: CodexIPCRouteIngress
        let codexIpcApprovalIngress: CodexIPCApprovalIngress
        let codexRolloutIngress: CodexRolloutIngress
        let codexThreadsIndexSource: CodexThreadsIndexOwner
        let codexEvidenceSource: CodexEvidenceSource
        let codexLivenessScanner: SessionLivenessScanner
        let claudeTranscriptIngress: ClaudeTranscriptIngress
        let claudeEvidenceSource: ClaudeEvidenceSource
        let claudeLivenessScanner: SessionLivenessScanner
        let openCodeSessionIndexSource: OpenCodeSessionIndexOwner
        let openCodeSessionIngress: OpenCodeSessionIngress
        let openCodeEvidenceSource: OpenCodeEvidenceSource
        let openCodeLivenessScanner: SessionLivenessScanner
        let grokBotIngress: GrokBotIngress
        let grokBotEvidenceSource: GrokBotEvidenceSource
        let grokBotLivenessScanner: SessionLivenessScanner
        let agentReadTickEngine: AgentReadTickEngine
        let claudeGuiSessionStoreSources: [ClaudeGUISessionStoreOwner]
        let claudeSessionRegistrySource: ClaudeSessionRegistryOwner
        let hookInstaller: HookInstaller
        let completionAdapter: CompletionNotificationAdapter
        let agentQuotaCoordinator: AgentQuotaCoordinator
        let codexQuotaSource: CodexAppServerQuotaSource
        let claudeQuotaSource: ClaudeStatusLineQuotaSource
        let codexGlobalStateOwner: CodexGlobalStateOwner
        let sessionViewedOutlet: SessionViewedFanout
        let sessionTokenUsageTracker: SessionTokenUsageTracker
        let tokenWidgetRuntime: TokenWidgetRuntimeCoordinator
        let keymapCoordinator: KeymapCoordinator
    }

    static func make(
        voiceCoordinator: VoiceSessionCoordinator,
        deviceEndpointStore: DeviceEndpointStore,
        runtimePort: any ScreenRuntimeTransport,
        inputDiagnostics: any ScreenInputDiagnosticsPort,
        pluginInput: any DevicePluginInputSource,
        projectionPort: any DisplayProjectionTransport,
        simulatedDevice: (any SimulatedEndpointLifecycle)?,
        settingsPort: any ScreenSettingsTransport,
        speakerRouteChanged: @escaping @Sendable (UInt64?, ScreenSettingsCoordinator.SpeakerGainOwner) -> Void,
        debugPort: any ScreenDebugTransport,
        maintenancePort: any FirmwareMaintenanceSessionStarter & ScreenFirmwareDeviceInspector & ScreenFirmwareDeviceRestartPort,
        providerTokenUsageReader: any ProviderTokenUsageSource,
        usageStatsStore: any UsageStatsStore
    ) -> Result {
        let agentMonitorTransport = HookTransport()
        let codexIpcReplyClient = CodexIPCReplyClient()
        let agentMonitorRouteRuntime = AgentWritebackCoordinator(
            transport: agentMonitorTransport,
            codexIpc: codexIpcReplyClient,
            codexApprovals: codexIpcReplyClient
        )
        let agentMonitorIngress = AgentMonitorBridgeIngress(
            routeRuntime: agentMonitorRouteRuntime,
            lanes: [
                // Claude declares no yield rule (design/reduction.md "Hook lane yielding").
                .claudeCode: HookLaneConfiguration(
                    adapter: ClaudeObservationAdapter.self,
                    pairingMechanisms: [.toolPermission, .elicitationBatch]
                ),
                // For Codex yield semantics see design/reduction.md "Hook lane yielding".
                .codex: HookLaneConfiguration(
                    adapter: CodexObservationAdapter.self,
                    policy: HookLanePolicy(approvalYield: [
                        .gui: .always, .unknown: .always, .cli: .autoDecidedOnly
                    ]),
                    pairingMechanisms: [.toolPermission]
                ),
                // OpenCode does not yield (whichever side answers first wins); approval frames carry their own tool-call id, so no cross-frame pairing is needed.
                .openCode: HookLaneConfiguration(
                    adapter: OpenCodeObservationAdapter.self,
                    pairingMechanisms: []
                )
            ],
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
        let claudeGuiSessionStoreSources: [(name: String, owner: ClaudeGUISessionStoreOwner)] =
            AgentMonitorPaths.claudeGuiSessionStoreDirectoryURLs().map { url in
                (name: url.deletingLastPathComponent().lastPathComponent,
                 owner: ClaudeGUISessionStoreOwner(directoryURL: url))
            }
        let claudeGuiSessionStoreOwners = claudeGuiSessionStoreSources.map(\.owner)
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
        // OpenCode TUI holder records: jump (anchor and TUI selection), persistent discovery, and holder evidence share one read surface;
        // jump reads only holder records and does not go through the session store.
        let openCodeViewerRegistry = OpenCodeViewerRegistry()
        let openCodeSessionIndex = OpenCodeSessionIndexOwner()
        let jumpExecutor = JumpAnchorExecutor.makeProduction(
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
            processLaunchTime: { ProcessStartTime.query($0) }
        )

        // Agent quota: the Codex official app-server provides the account-window source of truth. The desktop IPCRouter
        // does not promise to forward that RPC, so it cannot serve as the first-screen balance source. Device display consumes only through the projection
        // adapter and does not depend on process or protocol details.
        let codexQuotaSource = CodexAppServerQuotaSource(client: CodexAppServerQuotaClient())
        // Claude Code actively pushes statusLine usage; the standalone IPC listener does not enter session hook reduction.
        let claudeQuotaSource = ClaudeStatusLineQuotaSource(
            transport: HookTransport(sockets: [.claudeCode: claudeStatusLineSocketURL]),
            cache: ClaudeQuotaCache(fileURL: AgentMonitorPaths.stateDirectory().appendingPathComponent("claude-quota-cache.json")),
            desktopUsage: ClaudeDesktopUsageCacheReader(
                desktopDirectory: FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/Claude")
            ),
        )
        let agentQuotaCoordinator = AgentQuotaCoordinator(sources: [codexQuotaSource, claudeQuotaSource])

        // Read-layer viewed signal (design/read-layer.md "Unified read layer"): the Codex GUI unread list is persisted in
        // `~/.codex/.codex-global-state.json`; diffing the "disappearing edge" is the viewed event.
        // Unread synthesis belongs to the subscriber (device level 0x18/V5); the host level does not synthesize hasUnread;
        // this port is the device level's subscription point.
        let codexGlobalStateOwner = CodexGlobalStateOwner()
        // Read-signal outlet (design/read-layer.md "Unified read layer"): fan-in the two providers'
        // viewed edges → fan-out to consumers (Island debug synthesizer, CDC device link).
        // Stateless, best-effort; establishing and clearing unread is managed by each consumer, not this layer.
        var claudeViewedSources: [any SessionViewedSource] = [codexGlobalStateOwner]
        claudeViewedSources.append(contentsOf: claudeGuiSessionStoreOwners)
        let sessionViewedOutlet = SessionViewedFanout(
            viewedSources: claudeViewedSources
        )
        let codexAppRunning = CodexAppRunningDetector()
        let codexCliWindowDetector = CodexCLIWindowDetector()
        let codexReachabilityDetector = CodexReachabilityDetector(
            detector: codexCliWindowDetector,
            appRunning: codexAppRunning
        )
        let claudeProcessDetector = ClaudeProcessDetector()
        let claudeAppRunning = ClaudeAppRunningDetector()
        let agentReadTickEngine = AgentReadTickEngine()
        let tokenWidgetRuntime = TokenWidgetRuntimeCoordinator(enabledProviders: [], probe: { enabled, forceRefresh in
            var providers: Set<TokenWidgetProvider> = []
            if enabled.contains(.codex) {
                let codex = await codexReachabilityDetector.snapshot(forceRefresh: forceRefresh)
                if codex.guiHost != nil || !codex.windows.isEmpty { providers.insert(.codex) }
            }
            if enabled.contains(.claude),
               claudeAppRunning.isRunningNow() || claudeProcessDetector.hasLiveProcess() {
                providers.insert(.claude)
            }
            return providers
        })
        agentReadTickEngine.register(id: "token-widgets.runtime", interval: 3) {
            await tokenWidgetRuntime.refresh()
        }
        let tokenMetrics = AgentQuotaTokenMetricsProjection(
            coordinator: agentQuotaCoordinator,
            apiUsageReader: providerTokenUsageReader,
            runtime: tokenWidgetRuntime
        )

        let snapshotBuilder = DefaultDisplaySnapshotBuilder()
        let projectionPublisher = DeviceRuntimeIPCProjectionPublisher(transport: projectionPort)
        // The coordinator talks only to the "current device endpoint": real device and simulated device are relayed through it.
        let deviceEndpoint = ActiveDeviceEndpoint(
            transport: runtimePort, projectionPublisher: projectionPublisher, diagnostics: inputDiagnostics,
            pluginInput: pluginInput, simulated: simulatedDevice)
        let deviceVoice = ScreenVoiceInputCoordinator(
            capture: voiceCoordinator,
            voiceState: voiceCoordinator,
            focusedInputHandler: { kind in
                voiceCoordinator.routePhysicalControlEvent(PhysicalControlEvent(source: .screen, kind: kind))
            },
            log: { SlashVibeLog.log($0, category: .voice, level: $1) }
        )
        weak var screenDisplay: DisplayCoordinator?
        let txPowerCoordinator = TXPowerCoordinator(
            reader: DeviceRuntimeIPCDebugAdapter(transport: debugPort),
            endpoints: deviceEndpointStore,
            // The loopback endpoint (simulated device) has no controller to read: do not send reads to the real device's debug port.
            isSimulatedEndpoint: { [weak screenDisplay] in
                screenDisplay?.connectionState.isLoopback == true
            }
        )
        let keymapCoordinator = KeymapComposition.makeCoordinator()
        weak var tutorialDisplay: DisplayCoordinator?
        let displayCoordinator = DisplayCoordinator(
            voiceCoordinator: deviceVoice,
            taskObservation: agentMonitorCoordinator,
            questionResponsePort: agentMonitorCoordinator,
            displayBuilder: snapshotBuilder,
            transport: deviceEndpoint,
            projectionPublisher: deviceEndpoint,
            endpointStore: deviceEndpointStore,
            voiceInputHandler: { kind, target, otherCandidate in
                if let otherCandidate, kind == .pushToTalkPressed {
                    // Dictation inside the Screen's Other row is started by the display coordinator, which reports to the device.
                    screenDisplay?.beginScreenOtherDictation(otherCandidate)
                    return
                }
                // Tutorial owns its capture target. The physical-control branch's contextual
                // voice path must not bypass its interceptor into a real host session.
                if tutorialDisplay?.tutorial != nil {
                    voiceCoordinator.routePhysicalControlEvent(PhysicalControlEvent(source: .screen, kind: kind))
                    return
                }
                deviceVoice.handle(kind, target: target)
            },
            screenOtherDictation: deviceVoice,
            undoCurrentInputHandler: { voiceCoordinator.undoCurrentInput() },
            voiceInputResetHandler: { deviceVoice.reset() },
            txBatteryHandler: { battery, generation in
                txPowerCoordinator.receive(battery, bindingGeneration: generation)
            },
            tokenMetricsObservation: tokenMetrics,
            externalAppFocus: DeviceHostApplicationFocusAdapter(),
            jumpPort: DeviceHostSessionJumpAdapter(otherHosts: jumpExecutor, claudeGuiSessionID: claudeGuiSessionID),
            hostScrollPort: HostConversationScrollRouter(codex: CodexConversationScrollAdapter(), claude: claudeScroll),
            logHandler: { message, level in
                SlashVibeLog.log(message, category: .display, level: level)
            },
            sessionOrdering: {
                UserDefaults.standard.string(forKey: AppPreferenceKeys.AgentSessions.ordering)
                    .flatMap(AgentSessionOrdering.init(rawValue:)) ?? .default
            },
            keymap: { keymapCoordinator.snapshot.keymap },
            frontmostApplication: { KeymapComposition.frontmostApplication() },
            keymapActionHandler: KeymapComposition.actionHandler(voiceCoordinator: voiceCoordinator)
        )
        tutorialDisplay = displayCoordinator
        screenDisplay = displayCoordinator
        let screenSettingsCoordinator = ScreenSettingsCoordinator(
            transport: settingsPort,
            brightnessStore: ScreenSettingsCoordinator.BrightnessStore(
                // A missing key falls back to the default brightness; out-of-range stored values are clamped back to 20…100 (protocol quantization).
                load: {
                    let key = AppPreferenceKeys.DeviceScreen.brightness
                    guard UserDefaults.standard.object(forKey: key) != nil else {
                        return AppPreferenceKeys.DeviceScreen.defaultBrightness
                    }
                    let stored = UserDefaults.standard.integer(forKey: key)
                    return UInt8(min(max(stored, 20), 100))
                },
                persist: { UserDefaults.standard.set(Int($0), forKey: AppPreferenceKeys.DeviceScreen.brightness) }),
            legacyHostGainBasisPoints: {
                UInt16((SpeakerVolume.gain(from: .standard) *
                        Double(ScreenSpeakerVolumeReading.maximumBasisPoints)).rounded())
            },
            speakerRouteChanged: speakerRouteChanged,
            log: { SlashVibeLog.log($0, category: .display, level: $1) }
        )
        let screenFirmwareUpdate = ScreenFirmwareUpdateComposition.make(
            provider: maintenancePort,
            deviceInspector: maintenancePort,
            deviceRestarter: maintenancePort,
            currentScreenEndpoint: { [deviceEndpointStore] in
                await deviceEndpointStore.endpointRegistry[
                    DeviceEndpointStore.primaryScreenEndpointID
                ]
            },
            isVoiceBusy: { await voiceCoordinator.isBusyForDeviceMaintenance }
        )
        let screenDebugControlHandler = ScreenDebugComposition.make(
            transport: debugPort,
            provider: maintenancePort,
            firmwareCoordinator: screenFirmwareUpdate.coordinator
        )

        // Codex IPC lane: rollout-side sourceOnly question → IPC snapshot handle → writeBack.
        let codexIpcRouteIngress = CodexIPCRouteIngress(
            port: codexIpcReplyClient,
            routeRuntime: agentMonitorRouteRuntime
        )
        let codexIpcApprovalIngress = CodexIPCApprovalIngress(
            port: codexIpcReplyClient, routeRuntime: agentMonitorRouteRuntime
        )

        // Assembly order of the hook ingress chain and the outbound writeback chain (avoids circular dependencies):
        // HookTransport → AgentWritebackCoordinator(transport + IPC client) → AgentMonitorBridgeIngress(routeRuntime)
        //   → CompletionNotificationAdapter / JumpAnchorExecutor → Coordinator(routeRuntime ports) → ingress.attach(coordinator) + ingress.attach(transport)
        //   → IPC lane ingress(routeRuntime, IPC client) attach(coordinator)
        //   → transport.activate(). attach/activate are actor methods, awaited inside AppDependencies' Task.

        // `CodexRolloutIngress` — persistent ingress (Codex.app rollout). Discovery consumes the
        // threads persistent index source manifest stream (FSEvents + TTL), and line reads consume the tail pool (engine
        // 3s). Neither rollout directory enumeration nor session_index index reads exist — the index writer
        // was removed by Codex 26.928, so the index is no longer available.
        let codexThreadsIndexSource = CodexThreadsIndexOwner()
        let codexTailPool = FileTailPool()
        // The sole owner of reachability probing (lsof CLI window + GUI host process) — the ingress
        // reachability gate and liveness evidence share it on the same beat; a single probe instance.
        let codexRolloutIngress = CodexRolloutIngress(
            threadsIndex: codexThreadsIndexSource,
            tailPool: codexTailPool,
            appRunning: codexAppRunning,
            cliWindowDetector: codexCliWindowDetector,
            reachability: codexReachabilityDetector
        )

        // Division of labor among liveness evidence sources: the provider supplies only per-session evidence
        // (GUI visible / process held / none); channel merging (alive / absent / frozen) happens at the evidence source's
        // outlet `ProbeMerge`; lifecycle bookkeeping and zombie-round death judgment are in the shared
        // `SessionLivenessScanner` + `LivenessReducer`.
        // The evidence stream is driven by the engine's `codex.liveness` 3s beat calling `probeOnce()` to produce batches (the immediate
        // probe uses the same entry); the scanner only subscribes to the mapping.
        let codexEvidenceSource = CodexEvidenceSource(
            mapping: codexRolloutIngress,
            reachability: codexReachabilityDetector
        )
        let codexLivenessScanner = SessionLivenessScanner(
            evidence: codexEvidenceSource.evidence,
            emit: { updates in
                await agentMonitorCoordinator.ingest(updates)
            }
        )

        // Persistent ingress (Claude side): transcript disk-truth ingress + active scan.
        // Reachability is judged by session form: the live-session registry Claude Code maintains itself
        // (~/.claude/sessions/<pid>.json) + pgrep cross-check (SIGKILL orphan entries are not trusted)
        // + GUI Code list members (desktop app running ∧ not archived; ~/.claude is isomorphic to
        // Claude-3p/claude-code-sessions.
        // The ingress discovery gate is coarse-grained process existence ∨ desktop app running (the same signal source —
        // a GUI session's transcript has no corresponding claude process while inactive, so the gate must let it through).
        // Claude-side reads are owner-ized — GUI store source + registry source (FSEvents + TTL), tail
        // pool, unified tick engine; ingress consumes only the manifest stream and the line-increment stream, with no polling
        // loop or directory enumeration of its own.
        let fileTailPool = FileTailPool()
        let claudeSessionRegistrySource = ClaudeSessionRegistryOwner(
            livePIDs: { [claudeProcessDetector] in
                claudeProcessDetector.livePIDs()
            }
        )
        // Anchor reverse-derivation reads the registry / GUI store through the two manifest-source snapshot ports (tty / host resolution is still
        // process probing and stays in the resolver).
        let claudeAnchorResolver = ClaudeTerminalAnchorResolver(
            registrySnapshot: { [claudeSessionRegistrySource] in
                await claudeSessionRegistrySource.rawSnapshot()
            },
            livePIDs: { [claudeProcessDetector] in
                claudeProcessDetector.livePIDs()
            },
            guiSnapshot: { [claudeGuiSessionStoreOwners] in
                await Self.unionGuiSnapshot(of: claudeGuiSessionStoreOwners)
            },
            isAppRunning: { [claudeAppRunning] in
                claudeAppRunning.isRunningNow()
            }
        )
        let claudeTranscriptIngress = ClaudeTranscriptIngress(
            guiManifests: claudeGuiSessionStoreOwners,
            registryManifest: claudeSessionRegistrySource,
            tailPool: fileTailPool,
            isToolReachable: { [claudeProcessDetector, claudeAppRunning] in
                claudeProcessDetector.hasLiveProcess() || claudeAppRunning.isRunningNow()
            },
            isGuiRunning: { [claudeAppRunning] in
                claudeAppRunning.isRunningNow()
            },
            anchorResolver: { [claudeAnchorResolver] sessionID in
                await claudeAnchorResolver.anchor(for: sessionID)
            }
        )
        // Engine registration (done when Composition assembles an owner; the engine knows no business logic): the 3s group = the two tails
        // + threads index reconciliation (first-card fallback latency), the 10s group = GUI store / registry TTL + over-age eviction.
        // TTL / eviction registration of manifest sources and ingress goes through the protocol surface — onboarding a new provider = appending one entry to the array,
        // with no new registration block (tail pool and liveness evidence sources remain per-provider).
        agentReadTickEngine.register(id: "claude.tail", interval: 3) {
            fileTailPool.tick()
        }
        agentReadTickEngine.register(id: "codex.tail", interval: 3) {
            codexTailPool.tick()
        }
        var manifestOwners: [(id: String, interval: TimeInterval, owner: any SessionManifestSourceOwner)] =
            claudeGuiSessionStoreSources.map { name, owner in
                (id: "claude.gui-store[\(name)]", interval: 10, owner: owner)
            }
        manifestOwners.append(("claude.registry", 10, claudeSessionRegistrySource))
        manifestOwners.append(("codex.threads", 3, codexThreadsIndexSource))
        manifestOwners.append(("opencode.sessions", 3, openCodeSessionIndex))
        for (id, interval, owner) in manifestOwners {
            agentReadTickEngine.register(id: "\(id).ttl", interval: interval) {
                await owner.reconcile()
            }
        }
        // OpenCode persistent ingress and evidence (onboarding profile "Resource table"): discovery recognizes only TUI holders,
        // evidence is synthesized from the background service process + TUI holder records.
        let openCodeSessionIngress = OpenCodeSessionIngress(
            index: openCodeSessionIndex,
            viewers: openCodeViewerRegistry
        )
        let openCodeServiceDetector = OpenCodeServiceDetector()
        let openCodeEvidenceSource = OpenCodeEvidenceSource(
            mapping: openCodeSessionIngress,
            viewers: openCodeViewerRegistry,
            serviceRunning: { openCodeServiceDetector.isRunning() }
        )
        agentReadTickEngine.register(id: "opencode.viewers", interval: 3) { [openCodeSessionIngress] in
            await openCodeSessionIngress.refresh()
        }
        // Grok Bot: no hook and no manifest stream; the engine's 3s beat reads the local cache directly (no parsing if the fingerprint is unchanged).
        let grokBotAppRunning = CodexAppRunningDetector(bundleIdentifier: GrokBotJumpLink.bundleIdentifier)
        let grokBotIngress = GrokBotIngress(
            reader: GrokBotCacheReader(
                root: GrokBotCacheReader.defaultRoot(home: FileManager.default.homeDirectoryForCurrentUser)),
            appRunning: grokBotAppRunning
        )
        let grokBotEvidenceSource = GrokBotEvidenceSource(ingress: grokBotIngress, appRunning: grokBotAppRunning)
        let grokBotLivenessScanner = SessionLivenessScanner(
            evidence: grokBotEvidenceSource.evidence,
            emit: { update in
                await agentMonitorCoordinator.ingest(update)
            }
        )
        agentReadTickEngine.register(id: "grok.cache", interval: 3) { [grokBotIngress] in
            await grokBotIngress.tick()
        }
        agentReadTickEngine.register(id: "grok.liveness", interval: 3) { [grokBotEvidenceSource] in
            await grokBotEvidenceSource.probeOnce()
        }
        let persistedIngresses: [(id: String, ingress: any PersistedSessionOwner)] = [
            ("claude.transcript", claudeTranscriptIngress),
            ("codex.rollout", codexRolloutIngress),
            ("opencode.sessions", openCodeSessionIngress),
            ("grok.cache", grokBotIngress),
        ]
        for (id, ingress) in persistedIngresses {
            agentReadTickEngine.register(id: "\(id).stale-evict", interval: 10) {
                await ingress.evictStaleSessions(now: Date())
            }
        }
        // The Codex global-state source is a viewed-signal stream (not a manifest stream), and its TTL reconciliation is registered separately:
        // fallback diffing when FSEvents drops events; while the gate is disabled, views are replayed as late edges after recovery.
        agentReadTickEngine.register(id: "codex.global-state.ttl", interval: 10) {
            await codexGlobalStateOwner.reconcile()
        }
        // Liveness probing is merged into the engine. Within the 3s group it is ordered after the two tails (phase staggering); the immediate probe
        //(app activation / Island open) and the beat share the owner's probeOnce (actor-serialized).
        let claudeEvidenceSource = ClaudeEvidenceSource(
            mapping: claudeTranscriptIngress,
            registrySnapshot: { [claudeSessionRegistrySource] in
                await claudeSessionRegistrySource.rawSnapshot()
            },
            guiSnapshot: { [claudeGuiSessionStoreOwners] in
                await Self.unionGuiSnapshot(of: claudeGuiSessionStoreOwners)
            },
            appRunning: claudeAppRunning,
            livePIDs: { [claudeProcessDetector] in
                claudeProcessDetector.livePIDs()
            }
        )
        agentReadTickEngine.register(id: "claude.liveness", interval: 3) { [claudeEvidenceSource] in
            await claudeEvidenceSource.probeOnce()
        }
        agentReadTickEngine.register(id: "codex.liveness", interval: 3) { [codexEvidenceSource] in
            await codexEvidenceSource.probeOnce()
        }
        agentReadTickEngine.register(id: "opencode.liveness", interval: 3) { [openCodeEvidenceSource] in
            await openCodeEvidenceSource.probeOnce()
        }
        let openCodeLivenessScanner = SessionLivenessScanner(
            evidence: openCodeEvidenceSource.evidence,
            emit: { updates in
                await agentMonitorCoordinator.ingest(updates)
            }
        )
        let claudeLivenessScanner = SessionLivenessScanner(
            evidence: claudeEvidenceSource.evidence,
            emit: { updates in
                await agentMonitorCoordinator.ingest(updates)
            }
        )

        // Hook install orchestration (`HookConfigInstaller` / `RelayBinaryDeployer` / `HookManifestJournal` / `HookHealthInspector`,
        // orchestration order: deploy relay → install per-provider config → manifest → startup health.
        let hookInstaller = HookInstaller(
            relayBundledURL: Self.resolvedRelayBundledURL(),
            relayDestinationURL: AgentMonitorPaths.hookRelayURL(),
            manifestURL: AgentMonitorPaths.hookManifestURL(),
            providers: Self.hookProviderSpecs(),
            slashvibeVersion: Self.appVersion()
        )

        // Token usage derivation consumer (design/read-layer.md "Unified read layer"): each provider supplies its manifest
        // streams, tail pool and line-signal reader; the tracker counts only new lines and writes through the stats store.
        var claudeManifests: [any SessionManifestSource] = claudeGuiSessionStoreOwners
        claudeManifests.append(claudeSessionRegistrySource)
        let claudeUsageProvider = UsageProvider(
            id: "claude",
            manifests: claudeManifests,
            tailPool: fileTailPool,
            lineSignal: { line in
                ClaudeTranscriptTokenReader.signal(fromLine: line).map { signal in
                    UsageSignal(
                        usage: signal.assistantUsage.map {
                            UsageSignal.Usage.increment(
                                inputTokens: $0.inputTokens,
                                outputTokens: $0.outputTokens,
                                totalTokens: $0.totalTokens
                            )
                        },
                        isHumanPrompt: signal.isHumanPrompt
                    )
                }
            }
        )
        let codexUsageProvider = UsageProvider(
            id: "codex",
            manifests: [codexThreadsIndexSource],
            tailPool: codexTailPool,
            lineSignal: { line in
                CodexRolloutTokenReader.signal(fromLine: line).map { signal in
                    UsageSignal(
                        usage: signal.cumulativeUsage.map {
                            UsageSignal.Usage.cumulative(
                                inputTokens: $0.inputTokens,
                                outputTokens: $0.outputTokens,
                                totalTokens: $0.totalTokens
                            )
                        },
                        isHumanPrompt: signal.isHumanPrompt
                    )
                }
            }
        )
        let sessionTokenUsageTracker = SessionTokenUsageTracker(
            providers: [claudeUsageProvider, codexUsageProvider],
            store: usageStatsStore
        )

        return Result(
            displayCoordinator: displayCoordinator,
            deviceEndpoint: deviceEndpoint,
            screenSettingsCoordinator: screenSettingsCoordinator,
            txPowerCoordinator: txPowerCoordinator,
            wirelessHallCoordinator: screenFirmwareUpdate.hallCoordinator,
            deviceInitializationCoordinator: screenFirmwareUpdate.initializationCoordinator,
            deviceFirmwareWorkflowCoordinator: screenFirmwareUpdate.workflowCoordinator,
            deviceFirmwareUpdateCoordinator: screenFirmwareUpdate.deviceCoordinator,
            screenFirmwareUpdateCoordinator: screenFirmwareUpdate.coordinator,
            screenFirmwareImageInspector: screenFirmwareUpdate.imageInspector,
            screenOTAControlHandler: screenFirmwareUpdate.controlHandler,
            screenDebugControlHandler: screenDebugControlHandler,
            agentMonitorCoordinator: agentMonitorCoordinator,
            agentMonitorIngress: agentMonitorIngress,
            agentMonitorTransport: agentMonitorTransport,
            codexIpcReplyClient: codexIpcReplyClient,
            codexIpcRouteIngress: codexIpcRouteIngress,
            codexIpcApprovalIngress: codexIpcApprovalIngress,
            codexRolloutIngress: codexRolloutIngress,
            codexThreadsIndexSource: codexThreadsIndexSource,
            codexEvidenceSource: codexEvidenceSource,
            codexLivenessScanner: codexLivenessScanner,
            claudeTranscriptIngress: claudeTranscriptIngress,
            claudeEvidenceSource: claudeEvidenceSource,
            claudeLivenessScanner: claudeLivenessScanner,
            openCodeSessionIndexSource: openCodeSessionIndex,
            openCodeSessionIngress: openCodeSessionIngress,
            openCodeEvidenceSource: openCodeEvidenceSource,
            openCodeLivenessScanner: openCodeLivenessScanner,
            grokBotIngress: grokBotIngress,
            grokBotEvidenceSource: grokBotEvidenceSource,
            grokBotLivenessScanner: grokBotLivenessScanner,
            agentReadTickEngine: agentReadTickEngine,
            claudeGuiSessionStoreSources: claudeGuiSessionStoreOwners,
            claudeSessionRegistrySource: claudeSessionRegistrySource,
            hookInstaller: hookInstaller,
            completionAdapter: completionAdapter,
            agentQuotaCoordinator: agentQuotaCoordinator,
            codexQuotaSource: codexQuotaSource,
            claudeQuotaSource: claudeQuotaSource,
            codexGlobalStateOwner: codexGlobalStateOwner,
            sessionViewedOutlet: sessionViewedOutlet,
            sessionTokenUsageTracker: sessionTokenUsageTracker,
            tokenWidgetRuntime: tokenWidgetRuntime,
            keymapCoordinator: keymapCoordinator
        )
    }

    // MARK: - hook installer inputs

    /// Multi-root GUI snapshot merge (shared by anchor reverse-derivation / liveness evidence): entries are deduplicated by cliSessionID
    /// (the same session is not duplicated across stores, first come first served), and the whole is available if any root is available — all
    /// unavailable = empty set + false, consistent with the single-root narrowing semantics.
    private static func unionGuiSnapshot(
        of owners: [ClaudeGUISessionStoreOwner]
    ) async -> (entries: [ClaudeCodeGUISessionEntry], available: Bool) {
        var seen = Set<String>()
        var entries: [ClaudeCodeGUISessionEntry] = []
        var available = false
        for owner in owners {
            let snapshot = await owner.guiSnapshot()
            available = available || snapshot.available
            for entry in snapshot.entries where seen.insert(entry.cliSessionID).inserted {
                entries.append(entry)
            }
        }
        return (entries, available)
    }

    private static var claudeStatusLineSocketURL: URL {
        AgentMonitorPaths.stateDirectory().appendingPathComponent("claude-quota.sock")
    }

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

    /// Provider install spec (paths from AgentMonitorPaths, events from the `HookConfigInstaller` catalog).
    private static func hookProviderSpecs() -> [HookInstaller.ProviderSpec] {
        [
            .init(
                provider: "codex",
                configPath: AgentMonitorPaths.codexHooksURL().path,
                socketPath: AgentMonitorPaths.codexCLISocketURL().path,
                managedEvents: HookConfigInstaller.codexManagedEvents,
                format: .grouped,
                featureFlagPath: AgentMonitorPaths.codexConfigURL().path,
                managesHookTrust: true
            ),
            .init(
                provider: "claude",
                configPath: AgentMonitorPaths.claudeUserSettingsURL().path,
                socketPath: AgentMonitorPaths.claudeCodeSocketURL().path,
                managedEvents: HookConfigInstaller.claudeManagedEvents,
                format: .grouped,
                statusLineSocketPath: claudeStatusLineSocketURL.path
            ),
            .init(
                provider: "opencode",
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
            ),
        ]
    }
}
