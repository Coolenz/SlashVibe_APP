import AppKit
import Combine
import os
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import SlashVibeDeviceClient

@MainActor
struct AppDependencies {
    let pushToTalkSource: OnScreenPushToTalkSource
    let globalShortcutSource: GlobalShortcutToggleSource
    let rightCommandSource: GlobalRightCommandPushToTalkSource
    let rotaryTestSource: GlobalRotaryKeyTestSource
    let physicalControlSource: MergedPhysicalControlEventSource
    let audioInputSettingsStore: AudioInputSettingsStore
    let audioInputRoutingDiagnosticsStore: AudioInputRoutingDiagnosticsStore
    let windowSwitchOverlayStore: WindowSwitchOverlayStore
    let coordinator: VoiceSessionCoordinator
    let usageStatsStore: any UsageStatsStore
    let homeStats: HomeStatsCoordinator
    let displayCoordinator: DisplayCoordinator
    let screenSettingsCoordinator: ScreenSettingsCoordinator
    let deviceEndpointStore: DeviceEndpointStore
    let wirelessHallCoordinator: WirelessHallCalibrationCoordinator
    let deviceInitializationCoordinator: DeviceInitializationCoordinator
    let deviceFirmwareWorkflowCoordinator: DeviceFirmwareWorkflowCoordinator
    let deviceFirmwareUpdateCoordinator: DeviceFirmwareUpdateCoordinator
    let screenFirmwareUpdateCoordinator: ScreenFirmwareUpdateCoordinator
    let screenFirmwareImageInspector: any ScreenFirmwareImageInspector
    let screenRuntimeLifecycle: ScreenRuntimeLifecycle
    let hostDisplayPowerMonitor: HostDisplayPowerMonitor
    let hostDisplayStateRelay: DeviceRuntimeIPCHostStateRelay
    let recordingStateRelay: DeviceRuntimeIPCRecordingStateRelay
    let appServices: AppServices
    let applicationShell: ApplicationShell
    let recordingOverlayController: RecordingOverlayController
    let learnedWordToast: LearnedWordToastController
    let windowSwitchOverlayController: WindowSwitchOverlayController
    let agentIslandModel: AgentIslandModel
    let agentIslandOverlayController: AgentIslandOverlayController
    let agentMonitorCoordinator: AgentMonitorCoordinator
    let agentMonitorIngress: AgentMonitorBridgeIngress
    let agentMonitorTransport: HookTransport
    let hookInstaller: HookInstaller
    let completionAdapter: CompletionNotificationAdapter
    let onboardingState: OnboardingStateStore
    let activationGate: RuntimeActivationGate

    init(launchRole: AppLaunchRole) {
        let deviceEndpointStore = DeviceEndpointStore()
        // The device runtime runs as a helper subprocess: six ports + the side facade all go through IPC, and the supervisor handles
        // startup, backoff restart, and exit coordination (ADR 0009; port objects stay stable across helper restarts).
        // The connection and the supervisor share one log closure, categorized the same as the plugin display surface: a single `dev_log.sh devicePlugin`
        // filter shows the whole course of the helper (IPC session), host connection, and restart scheduling.
        let deviceRuntimeLog: @Sendable (String, LogLevel) -> Void = { message, level in
            SlashVibeLog.log(message, category: .devicePlugin, level: level)
        }
        let deviceRuntime = DeviceRuntimeIPCClient(log: deviceRuntimeLog)
        let deviceRuntimeSupervisor = DeviceRuntimeHelperSupervisor(
            client: deviceRuntime, log: deviceRuntimeLog)
        let runtimePort = deviceRuntime.runtime
        let projectionPort = deviceRuntime.projection
        let settingsPort = deviceRuntime.settings
        let debugPort = deviceRuntime.debug
        let maintenancePort = deviceRuntime.maintenance
        let simulatedAudio = SimulatedDeviceAudio()
        let physicalControls = PhysicalControlComposition.make(simulatedAudio: simulatedAudio)
        // The simulated device is a device endpoint: when present and the real device is not ready it takes over the device service, and when the real device is ready it yields;
        // it is always a simulated screen inside the host and does not mirror the real device. The coordinator and the simulated device window share the same simulated device.
        // Its display surface must be notified on stream entry and exit: build the device first, then hand the display surface to plugin assembly.
        let simulatedDevice = SimulatedDevice(
            renderer: DeviceFirmwareRenderer.shared,
            speaker: simulatedAudio.speaker,
            log: { SlashVibeLog.log($0, category: .display, level: $1) })
        let simulatedDisplaySink = SimulatedDeviceDisplaySink(displayModeChanged: { entering in
            await simulatedDevice.displayModeChanged(enteringStreaming: entering)
        })

        let appDatabase: AppSQLiteDatabase
        do {
            if OnboardingVisualPreview.isEnabled {
                let previewURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("SlashVibe-Onboarding-Preview-\(UUID().uuidString)", isDirectory: true)
                    .appendingPathComponent("preview.sqlite")
                appDatabase = try AppSQLiteDatabase(databaseURL: previewURL)
            } else {
                appDatabase = try AppSQLiteDatabase()
            }
        } catch {
            preconditionFailure("App SQLite database failed to initialize: \(error)")
        }

        let usageStats = UsageStatsComposition.make(database: appDatabase)
        let usageStatsStore = usageStats.store
        let dictionary = DictionaryComposition.make(database: appDatabase)
        let dictionaryStore = dictionary.store
        let learnedWordToast = LearnedWordToastController(dictionary: dictionary.coordinator)
        self.learnedWordToast = learnedWordToast
        let records = RecordsComposition.make(database: appDatabase)
        let speakerRoute = OSAllocatedUnfairLock<(usbRegistryID: UInt64?, gainOwner: ScreenSettingsCoordinator.SpeakerGainOwner)>(
            initialState: (nil, .unknown))
        let devicePlugins = DevicePluginComposition.make(
            deviceRuntime: deviceRuntime,
            deviceMicrophone: physicalControls.pluginDeviceMicAudioInputSource,
            simulatedAudio: simulatedAudio,
            simulatedDisplaySink: simulatedDisplaySink,
            systemMicAudioInputSource: physicalControls.pluginSystemMicAudioInputSource,
            physicalSpeaker: UACSpeakerOutput(deviceProvider: {
                let route = speakerRoute.withLock { $0 }
                guard route.gainOwner != .unknown,
                      route.gainOwner != .screen || route.usbRegistryID != nil else { return nil }
                return SlashVibeUACDeviceCatalog.slashVibeSpeakerDevice(preferredUSBRegistryID: route.usbRegistryID)
            }, hostGainForOutput: { outputUSBRegistryID in
                let route = speakerRoute.withLock { $0 }
                guard route.usbRegistryID == nil || route.usbRegistryID == outputUSBRegistryID else { return nil }
                switch route.gainOwner {
                case .unknown: return nil
                case .host: return SpeakerVolume.gain(from: .standard)
                case .screen: return outputUSBRegistryID == nil ? nil : 1
                }
            }),
            isSystemInputAvailable: { AudioInputDeviceCatalog.defaultInputDevice() != nil },
            isMicrophonePermissionGranted: {
                physicalControls.pluginSystemMicAudioInputSource.currentRecordPermissionStatus() == .granted
            },
            language: AppLocale.resolvedIdentifier)
        // Host display state has two consumers: the device link's `0x33` report, and the screen display service's screen-off policy
        // (when the Mac screen turns off the plugin picture goes off together with the built-in source). Host state before session establishment is unknown.
        let hostDisplayStateRelay = DeviceRuntimeIPCHostStateRelay(
            connectionStates: runtimePort.connectionStates,
            send: { state, generation in
                try await deviceRuntime.sendHostDisplayState(state, expectedGeneration: generation)
            }
        )
        let pluginDisplay = devicePlugins.display
        let hostDisplayPowerMonitor = HostDisplayPowerMonitor { state in
            hostDisplayStateRelay.update(state)
            Task { await pluginDisplay.setHostDisplayPower(state) }
        }
        self.hostDisplayStateRelay = hostDisplayStateRelay
        self.hostDisplayPowerMonitor = hostDisplayPowerMonitor
        // When dictation capture is on the Screen's microphone, notify the device of start and stop via `0x2A` at address 1.
        // Recording state belongs only to the real device and the simulated device mirror does not consume this message, so bind directly to the runtime port without endpoint arbitration.
        let recordingStateRelay = DeviceRuntimeIPCRecordingStateRelay(
            connectionStates: runtimePort.connectionStates,
            send: { state, generation in
                try await runtimePort.sendRecordingState(state, expectedGeneration: generation)
            }
        )
        self.recordingStateRelay = recordingStateRelay

        let speech = SpeechComposition.make(
            physicalControls: physicalControls,
            devicePlugins: devicePlugins.coordinator,
            usageStatsStore: usageStatsStore,
            historyRecorder: records.coordinator,
            audioRecorder: records.audioRecorder,
            recordingCue: recordingStateRelay,
            hotWordsProvider: {
                do {
                    return try await dictionaryStore.fetchHotWords()
                } catch {
                    SlashVibeLog.log(
                        "Failed to read user dictionary hot words; continuing with empty hot words: \(error)",
                        category: .voice,
                        level: .warning
                    )
                    return []
                }
            },
            learnFromCorrection: { [coordinator = dictionary.coordinator, learnedWordToast] correction in
                do {
                    let learned = try await coordinator.learn(from: correction)
                    if !learned.isEmpty {
                        SlashVibeLog.log("auto-learn added \(learned.count) word(s) to the dictionary", category: .voice)
                        await learnedWordToast.show(learned)
                    }
                } catch {
                    SlashVibeLog.log("auto-learn failed; dictionary unchanged: \(error)", category: .voice, level: .warning)
                }
            }
        )
        // The failed-record manual retry engine depends on speech's WS link; composition order comes after records, so inject it here
        records.coordinator.attachRetryEngine(speech.dictationRetryEngine)
        let recordsPageModel = RecordsPageModel(
            coordinator: records.coordinator,
            audioPlayer: records.audioPlayer,
            waveformReader: records.audioWaveformReader
        )
        Task { [recordsPageModel] in
            await recordsPageModel.applyRetention(days: UserDefaults.standard.integer(forKey: AppPreferenceKeys.Records.retentionDays))
        }
        let agent = AgentComposition.make(
            voiceCoordinator: speech.coordinator,
            deviceEndpointStore: deviceEndpointStore,
            runtimePort: runtimePort,
            inputDiagnostics: deviceRuntime,
            pluginInput: deviceRuntime,
            projectionPort: projectionPort,
            simulatedDevice: simulatedDevice,
            settingsPort: settingsPort,
            speakerRouteChanged: { usbRegistryID, gainOwner in
                speakerRoute.withLock { $0 = (usbRegistryID, gainOwner) }
            },
            debugPort: debugPort,
            maintenancePort: maintenancePort,
            providerTokenUsageReader: usageStats.providerTokenUsageReader,
            usageStatsStore: usageStatsStore
        )
        // Which endpoint it is is decided by the device-availability observer: its endpoint stream connects to the device endpoint the coordinator faces.
        Task {
            await agent.deviceEndpoint.follow(devicePlugins.availability.makeEndpointStream())
        }
        let tutorialInputDiagnosticsBinding = OnboardingInputDiagnosticsBinding()
        // CLI control plane handler registration: the helper serves the socket at a fixed path, and requests
        // are delivered back to this process via IPC; registration precedes helper startup, so reconnects do not lose handlers.
        Task {
            await deviceRuntime.setScreenOTAHandler { request in
                await agent.screenOTAControlHandler.handle(request)
            }
            await deviceRuntime.setScreenDebugHandler { request in
                await agent.screenDebugControlHandler.handle(request)
            }
        }
        // Simulated device window: when present (switch on and window showing), hand it to the availability observer to arbitrate whether to take over the device service.
        let devicePluginStore = DevicePluginStore(
            coordinator: devicePlugins.coordinator, display: devicePlugins.display)
        // The dictation device microphone follows the device endpoint; the endpoint stream comes from the device-availability observer.
        Task { await physicalControls.deviceMicrophone.follow(devicePlugins.availability.makeEndpointStream()) }
        DevicePluginComposition.routeSourceSwitchRequests(
            endpoint: agent.deviceEndpoint, display: devicePlugins.display)
        DevicePluginComposition.routePluginInputEvents(
            endpoint: agent.deviceEndpoint, display: devicePlugins.display)
        DeviceWindowPanel.shared.bind(
            display: agent.displayCoordinator,
            availability: devicePlugins.availability,
            device: simulatedDevice,
            defaults: .standard,
            plugins: devicePluginStore
        )
        speech.coordinator.setPhysicalControlEventInterceptor {
            [weak displayCoordinator = agent.displayCoordinator] event in
            return displayCoordinator?.routePhysicalControlEventForTutorial(event) ?? false
        }

        let update = SoftwareUpdateComposition.make(
            authenticatedSession: speech.authenticatedSession,
            isVoiceBusy: { [voiceCoordinator = speech.coordinator] in
                await voiceCoordinator.isBusyForDeviceMaintenance
            },
            workflow: agent.deviceFirmwareWorkflowCoordinator,
            lightQueries: deviceRuntime.maintenance
        )
        speech.coordinator.setUndoInputInterceptor {
            [weak display = agent.displayCoordinator] in
            guard let tutorial = display?.tutorial else { return false }
            tutorial.undoCurrentInput()
            return true
        }

        self.pushToTalkSource = physicalControls.pushToTalkSource
        self.globalShortcutSource = physicalControls.globalShortcutSource
        self.rightCommandSource = physicalControls.rightCommandSource
        self.rotaryTestSource = physicalControls.rotaryTestSource
        self.physicalControlSource = physicalControls.physicalControlSource
        self.audioInputSettingsStore = physicalControls.audioInputSettingsStore
        self.audioInputRoutingDiagnosticsStore = physicalControls.audioInputRoutingDiagnosticsStore
        self.windowSwitchOverlayStore = speech.windowSwitchOverlayStore
        self.coordinator = speech.coordinator
        self.usageStatsStore = usageStatsStore
        // The home usage snapshot source is assembled after the token derivation consumer: pulses come from the tracker's persistence.
        let homeStats = HomeStatsCoordinator(
            store: usageStatsStore,
            completions: agent.sessionTokenUsageTracker.updates,
            log: { SlashVibeLog.log($0, category: .stats) }
        )
        homeStats.start()
        self.homeStats = homeStats
        self.displayCoordinator = agent.displayCoordinator
        self.screenSettingsCoordinator = agent.screenSettingsCoordinator
        self.deviceEndpointStore = deviceEndpointStore
        self.wirelessHallCoordinator = agent.wirelessHallCoordinator
        self.deviceInitializationCoordinator = agent.deviceInitializationCoordinator
        self.deviceFirmwareWorkflowCoordinator = agent.deviceFirmwareWorkflowCoordinator
        self.deviceFirmwareUpdateCoordinator = agent.deviceFirmwareUpdateCoordinator
        self.screenFirmwareUpdateCoordinator = agent.screenFirmwareUpdateCoordinator
        self.screenFirmwareImageInspector = agent.screenFirmwareImageInspector
        let screenRuntimeLifecycle = ScreenRuntimeLifecycle(
            startDisplayRuntime: { agent.displayCoordinator.start() },
            stopDisplayRuntime: {
                // The on-screen session is released before the display runtime: the release hands the picture back to the dashboard via the device link, which cannot deliver once the link is closed.
                await devicePlugins.deviceLeaving()
                await agent.displayCoordinator.stop()
            }
        )
        self.screenRuntimeLifecycle = screenRuntimeLifecycle

        // `CodexRolloutIngress` (Codex.app rollout), `HookTransport` and the like are only constructed;
        // attach / start is brought up by RuntimeActivationGate after onboarding completes.
        let monitorCoordinator = agent.agentMonitorCoordinator
        let codexRolloutIngress = agent.codexRolloutIngress
        // The immediate probe directly drives the evidence owners (beat and immediate probes share probeOnce, actor-serialized).
        // The Island peek inline probe path shares this array; a disabled provider's owner idles itself
        // via its internal isStarted guard, so no need to filter by consent here.
        let livenessEvidenceOwners: [any LivenessEvidenceOwner] = [
            agent.codexEvidenceSource,
            agent.claudeEvidenceSource
        ]
        let claudeTranscriptIngress = agent.claudeTranscriptIngress
        let monitorIngress = agent.agentMonitorIngress
        let monitorTransport = agent.agentMonitorTransport
        let codexIpcReplyClient = agent.codexIpcReplyClient
        let codexIpcRouteIngress = agent.codexIpcRouteIngress
        let codexIpcApprovalIngress = agent.codexIpcApprovalIngress
        let agentQuotaCoordinator = agent.agentQuotaCoordinator
        let codexQuotaSource = agent.codexQuotaSource
        let claudeQuotaSource = agent.claudeQuotaSource
        let hookInstaller = agent.hookInstaller
        let completionAdapter = agent.completionAdapter
        // Island unread debug synthesizer (device stand-in): consumes the outlet's viewed signal + completion notification
        // + snapshot, and the app layer manages unread itself; jump's local viewed is marked by the model callback markViewed.
        let islandUnreadTracker = IslandUnreadTracker(
            completionAdapter: completionAdapter,
            viewedOutlet: agent.sessionViewedOutlet,
            makeSnapshotStream: { await monitorCoordinator.makeSnapshotStream() }
        )
        let islandModel = AgentIslandModel(
            coordinator: monitorCoordinator,
            defaults: .standard,
            quota: agentQuotaCoordinator,
            unread: islandUnreadTracker,
            onPeekOpen: {
                // Island peek path for the immediate probe (isomorphic to app activation; the log carries the trigger source).
                SlashVibeLog.log(
                    "liveness.probe immediate source=islandPeekOpen owners=\(livenessEvidenceOwners.count)",
                    category: .agent,
                    level: .debug
                )
                for owner in livenessEvidenceOwners {
                    await owner.probeOnce()
                }
            }
        )
        let islandOverlay = AgentIslandOverlayController(model: islandModel, defaults: .standard)
        self.agentIslandModel = islandModel
        self.agentIslandOverlayController = islandOverlay
        self.agentMonitorCoordinator = monitorCoordinator
        self.agentMonitorIngress = monitorIngress
        self.agentMonitorTransport = monitorTransport
        self.hookInstaller = hookInstaller
        self.completionAdapter = completionAdapter

        let hookIntegration = HookIntegrationStore(
            defaults: .standard,
            installer: hookInstaller
        )
        // Provider data plane component bundle: the monitoring switch (consent) starts and stops each bundle as a whole.
        let claudePlane = ProviderDataPlane(
            provider: HookIntegrationStore.Provider.claudeCode.rawValue,
            product: .claudeCode,
            persistedIngress: claudeTranscriptIngress,
            manifestSources: agent.claudeGuiSessionStoreSources.map { $0 as any SessionManifestSourceOwner }
                + [agent.claudeSessionRegistrySource as any SessionManifestSourceOwner],
            viewedSources: agent.claudeGuiSessionStoreSources,
            evidenceOwner: agent.claudeEvidenceSource,
            scanner: agent.claudeLivenessScanner,
            attachConsumers: { [monitorCoordinator, claudeTranscriptIngress] in
                await monitorCoordinator.attach(claudeTranscriptIngress)
            },
            activateExtras: { [claudeQuotaSource] in
                await claudeQuotaSource.activate()
            },
            deactivateExtras: { [claudeQuotaSource] in
                await claudeQuotaSource.deactivate()
            },
            shutdownExtras: { [claudeQuotaSource] in
                await claudeQuotaSource.shutdown()
            }
        )
        let codexPlane = ProviderDataPlane(
            provider: HookIntegrationStore.Provider.codex.rawValue,
            product: .codex,
            persistedIngress: codexRolloutIngress,
            manifestSources: [agent.codexThreadsIndexSource],
            viewedSources: [agent.codexGlobalStateOwner],
            evidenceOwner: agent.codexEvidenceSource,
            scanner: agent.codexLivenessScanner,
            attachConsumers: { [monitorCoordinator, codexRolloutIngress, codexIpcRouteIngress, codexIpcApprovalIngress] in
                await monitorCoordinator.attach(codexRolloutIngress)
                await codexIpcRouteIngress.attach(monitorCoordinator)
                await codexIpcApprovalIngress.attach(monitorCoordinator)
            },
            activateExtras: { [codexIpcRouteIngress, codexIpcApprovalIngress, codexQuotaSource] in
                await codexIpcRouteIngress.activate()
                await codexIpcApprovalIngress.activate()
                codexQuotaSource.activate()
            },
            deactivateExtras: { [codexIpcRouteIngress, codexIpcApprovalIngress, codexIpcReplyClient, codexQuotaSource] in
                await codexIpcRouteIngress.deactivate()
                await codexIpcApprovalIngress.deactivate()
                await codexQuotaSource.deactivate()
                await codexIpcReplyClient.deactivate()
            },
            shutdownExtras: { [codexIpcRouteIngress, codexIpcApprovalIngress, codexIpcReplyClient, codexQuotaSource] in
                await codexQuotaSource.shutdown()
                await codexIpcReplyClient.shutdown()
                await codexIpcRouteIngress.shutdown()
                await codexIpcApprovalIngress.shutdown()
            }
        )
        // OpenCode: real-time frames go through the shared hook lane; the data plane has only the manifest, persistent discovery, and liveness evidence,
        // with no viewed signal or quota source (onboarding profile "Resource table").
        let openCodeIngress = agent.openCodeSessionIngress
        let openCodePlane = ProviderDataPlane(
            provider: HookIntegrationStore.Provider.openCode.rawValue,
            product: .openCode,
            persistedIngress: openCodeIngress,
            manifestSources: [agent.openCodeSessionIndexSource],
            viewedSources: [],
            evidenceOwner: agent.openCodeEvidenceSource,
            scanner: agent.openCodeLivenessScanner,
            attachConsumers: { [monitorCoordinator, openCodeIngress] in
                await monitorCoordinator.attach(openCodeIngress)
            },
            activateExtras: {},
            deactivateExtras: {},
            shutdownExtras: {}
        )
        // Codex IPC lane diagnostics stream (route registration / parse failure / connection reset):
        // per the silence policy convention it does not enter user-visible UI, only logs.
        Task { @MainActor [codexIpcRouteIngress] in
            let events = await codexIpcRouteIngress.events
            for await event in events {
                switch event {
                case .routeRegistered(let conversationID, let requestKey):
                    SlashVibeLog.log(
                        "codexIpc.routeRegistered conv=\(String(conversationID.prefix(8))) request=\(String(requestKey.prefix(20)))",
                        category: .agent,
                        level: .debug
                    )
                case .resolveFailed(let requestKey, let reason):
                    SlashVibeLog.log(
                        "codexIpc.resolveFailed request=\(String(requestKey.prefix(20))) reason=\(reason)",
                        category: .agent,
                        level: .warning
                    )
                case .connectionReset(let removedRouteCount):
                    SlashVibeLog.log(
                        "codexIpc.connectionReset removedRoutes=\(removedRouteCount)",
                        category: .agent,
                        level: .warning
                    )
                }
            }
        }
        let grokBotPlane = ProviderDataPlane(
            provider: "grok",
            product: .grokBot,
            persistedIngress: agent.grokBotIngress,
            manifestSources: [],
            viewedSources: [],
            evidenceOwner: agent.grokBotEvidenceSource,
            scanner: agent.grokBotLivenessScanner,
            attachConsumers: { [monitorCoordinator, grokBotIngress = agent.grokBotIngress] in
                await monitorCoordinator.attach(grokBotIngress)
            },
            activateExtras: {},
            deactivateExtras: {},
            shutdownExtras: {},
            readOnlySwitch: { [hookIntegration] in hookIntegration.grokBotEnabled }
        )
        let agentMonitoring = AgentMonitoringRuntime(
            monitorCoordinator: monitorCoordinator,
            hookInstaller: hookInstaller,
            hookIntegration: hookIntegration,
            agentReadTickEngine: agent.agentReadTickEngine,
            tokenWidgetRuntime: agent.tokenWidgetRuntime,
            planes: [claudePlane, codexPlane, openCodePlane, grokBotPlane],
            monitorIngress: monitorIngress,
            monitorTransport: monitorTransport,
            sessionViewedOutlet: agent.sessionViewedOutlet,
            islandUnreadTracker: islandUnreadTracker,
            sessionTokenUsageTracker: agent.sessionTokenUsageTracker,
            agentQuotaCoordinator: agentQuotaCoordinator,
            completionAdapter: completionAdapter,
            islandOverlay: islandOverlay
        )
        // Consent changes (settings switch / patrol auto-off) → that provider's data plane is turned on/off incrementally.
        hookIntegration.onConsentChanged = { [agentMonitoring] _ in
            Task { await agentMonitoring.applyConsent() }
        }
        // The hook health patrol hangs on the unified read layer's tick engine (60s tier): the healthy beat is a pure file read, and only drift goes through
        // self-heal; the engine starts and stops with runtime start/suspend, so patrol and monitoring lifecycle share one phase.
        agent.agentReadTickEngine.register(id: "hooks.health", interval: 60) { [agentMonitoring] in
            await agentMonitoring.runHookHealthPass()
        }

        let onboardingState = OnboardingStateStore(defaults: .standard)
        self.onboardingState = onboardingState

        let browserSignIn = BrowserSignInFlow(
            configuration: .official(),
            exchanger: SlashVibeAuthClient(),
            adoptTokens: { [authSession = speech.authSession] tokens in await authSession.adopt(tokens) },
            openURL: { url in await MainActor.run { NSWorkspace.shared.open(url) } }
        )
        let credentialService = BrowserSignInStore(
            authSession: speech.authSession,
            signInFlow: browserSignIn,
            openMainWindow: { HomeWindowOpener.requestOpenAfterBrowser() },
            refreshOnInitialization: !OnboardingVisualPreview.isEnabled,
            onAuthenticated: { [sceneRulesStore = speech.sceneRulesStore, capabilitiesClient = speech.capabilitiesClient] in
                await sceneRulesStore.forceRefresh()
                await capabilitiesClient.invalidate()
            }
        )
        let recordingService = RecordingStore(
            coordinator: speech.coordinator,
            pushToTalkSource: physicalControls.pushToTalkSource,
            isOnboardingCompleted: { [onboardingState] in onboardingState.isCompleted }
        )
        let activationGate = RuntimeActivationGate(
            credentials: credentialService,
            onboardingState: onboardingState,
            launchRole: launchRole,
            coordinator: speech.coordinator,
            globalShortcutSource: physicalControls.globalShortcutSource,
            rightCommandSource: physicalControls.rightCommandSource,
            rotaryTestSource: physicalControls.rotaryTestSource,
            screenRuntimeLifecycle: screenRuntimeLifecycle,
            screenSettingsCoordinator: agent.screenSettingsCoordinator,
            screenFirmwareUpdateCoordinator: agent.screenFirmwareUpdateCoordinator,
            agentMonitoring: agentMonitoring,
            capabilitiesClient: speech.capabilitiesClient,
            transcriptPublisher: speech.focusedTextTranscriptPublisher,
            updateRuntime: update.runtime
        )
        self.activationGate = activationGate

        let loginItem = LoginItemController()
        LaunchAtLoginDefault.apply(loginItem, defaults: .standard)
        self.appServices = AppServices(
            recording: recordingService,
            credentials: credentialService,
            speechSettings: speech.speechSettingsStore,
            capabilitiesProvider: speech.capabilitiesClient,
            userDictionary: dictionary.coordinator,
            usageStatsStore: usageStatsStore,
            homeStats: homeStats,
            dictationHistory: records.coordinator,
            recordsPageModel: recordsPageModel,
            audioInputSettings: physicalControls.audioInputSettingsStore,
            audioInputRoutingDiagnostics: physicalControls.audioInputRoutingDiagnosticsStore,
            displayCoordinator: agent.displayCoordinator,
            screenSettingsCoordinator: agent.screenSettingsCoordinator,
            txPowerCoordinator: agent.txPowerCoordinator,
            screenBoardLEDCoordinator: ScreenLEDCoordinator(
                port: deviceRuntime.boardLED, endpoints: deviceEndpointStore
            ),
            wirelessHallCoordinator: agent.wirelessHallCoordinator,
            deviceInitializationCoordinator: agent.deviceInitializationCoordinator,
            deviceFirmwareWorkflowCoordinator: agent.deviceFirmwareWorkflowCoordinator,
            deviceFirmwareUpdateCoordinator: agent.deviceFirmwareUpdateCoordinator,
            screenFirmwareUpdateCoordinator: agent.screenFirmwareUpdateCoordinator,
            screenFirmwareImageInspector: agent.screenFirmwareImageInspector,
            softwareUpdateCoordinator: update.softwareUpdateCoordinator,
            deviceFirmwareRemoteUpdateFlow: update.deviceFirmwareRemoteUpdateFlow,
            updateBadgeStore: update.badgeStore,
            devicePlugins: devicePlugins.coordinator,
            deviceMicAccess: devicePlugins.micAccess,
            devicePluginDisplay: devicePlugins.display,
            devicePluginResources: devicePlugins.resources,
            onboarding: onboardingState,
            hookIntegration: hookIntegration,
            onboardingVoicePreview: OnboardingVoicePreview(
                begin: { [activationGate] in activationGate.beginVoicePreview() },
                end: { [activationGate] in activationGate.endVoicePreview() },
                prepareTutorial: { [activationGate, speech, agent] tutorial in
                    tutorial.boardIsAcknowledged = { [weak display = agent.displayCoordinator] in display?.tutorialBoardAcknowledged == true }
                    tutorial.voiceIsRecording = { [weak coordinator = speech.coordinator] in coordinator?.snapshot.state == .recording }
                    tutorial.cancelVoice = { [weak coordinator = speech.coordinator] in coordinator?.cancelCaptureFromOverlay() }
                    tutorial.boardChanged = { [weak display = agent.displayCoordinator] board in
                        display?.setTutorialBoard(board)
                    }
                    // The host presses left on the user's behalf: sent down via the current device endpoint, and the list is likewise returned to when the simulated device takes over.
                    tutorial.returnToList = { [weak endpoint = agent.deviceEndpoint] in
                        Task { try? await endpoint?.sendInputCommand(.switchBoardPrevious) }
                    }
                    agent.displayCoordinator.tutorial = tutorial
                    tutorialInputDiagnosticsBinding.start(
                        inputDiagnostics: agent.deviceEndpoint.inputDiagnostics,
                        display: agent.displayCoordinator
                    )
                    speech.coordinator.tutorialCompletionHandler = { [weak tutorial] completion in
                        tutorial?.receive(completion)
                    }
                    tutorial.start()
                    await activationGate.beginTutorialPreview()
                },
                finishTutorial: { [activationGate, speech, agent] in
                    tutorialInputDiagnosticsBinding.stop()
                    await speech.coordinator.cancelCaptureAndWait()
                    agent.displayCoordinator.tutorial?.stop()
                    agent.displayCoordinator.tutorial = nil
                    speech.coordinator.tutorialCompletionHandler = nil
                    activationGate.endVoicePreview()
                    await activationGate.deactivateAll()
                },
                pollTutorialDevice: { [weak endpoint = agent.deviceEndpoint, weak display = agent.displayCoordinator] in
                    // The source of truth for step → request composition is DeviceTutorialCoordinator.devicePollPlan; here only a mechanical plan → transport translation is done.
                    switch display?.tutorial?.devicePollPlan {
                    case .diagnostics: try? await endpoint?.requestInputDiagnostics()
                    case .idle, nil: break
                    }
                },
                cancelTutorialVoice: { [speech] in speech.coordinator.cancelCaptureFromOverlay() }
            ),
            devicePluginStore: devicePluginStore,
            keymap: agent.keymapCoordinator,
            loginItem: loginItem
        )

        self.appServices.pluginNoticeFeed?.isDeveloperMode = {
            UserDefaults.standard.bool(forKey: AppPreferenceKeys.Developer.mode)
        }
        self.applicationShell = ApplicationShell(appServices: self.appServices)
        // Software update "Restart now" goes through AppRelauncher; AppServices is created before the shell,
        // and is exposed to the UI as a closure that can be wired later.
        self.appServices.requestRelaunch = { [applicationShell] in
            AppRelauncher.relaunchAndQuit(shell: applicationShell)
        }
        // Disk is the source of truth, with no history cache written to disk. Exit takes the termination path, distinct from sign-out's recoverable deactivation.
        applicationShell.onQuit = { [
            activationGate, hostDisplayPowerMonitor, hostDisplayStateRelay, recordingStateRelay,
            deviceRuntimeSupervisor, deviceRuntime, devicePlugins
        ] in
            hostDisplayPowerMonitor.stop()
            hostDisplayStateRelay.stop()
            recordingStateRelay.stop()
            // The plugin subsystem shuts down before gate deactivation: gate deactivation stops the device display runtime, and releasing the on-screen content must reach the device
            // via IPC before the link closes, and the final state must also be hostStopping (the wait limit is the stop
            // timeout; ADR 0007 decision 7).
            await devicePlugins.stop()
            await activationGate.shutdownAll()
            await deviceRuntimeSupervisor.stop()
            await deviceRuntime.shutdown()
        }

        self.recordingOverlayController = RecordingOverlayController(coordinator: speech.coordinator)
        self.windowSwitchOverlayController = WindowSwitchOverlayController(store: speech.windowSwitchOverlayStore)

        // Initial evaluation: signed in and onboarding complete → activate; otherwise stay deactivated and wait for onboarding.
        activationGate.reevaluate()
        hostDisplayStateRelay.start()
        recordingStateRelay.start()
        hostDisplayPowerMonitor.start()
        if launchRole.startsDeviceHardware {
            let notices = appServices.notices
            Task {
                await deviceRuntimeSupervisor.setHealthHandler { healthy, reason in
                    Task { @MainActor in DeviceServiceNotice.update(notices, healthy: healthy, reason: reason) }
                }
                await deviceRuntimeSupervisor.start()
            }
        }
        Task { await devicePlugins.start() }
    }
}

@MainActor
enum RuntimeBootstrap {
    static func start(
        launchRole: AppLaunchRole,
        startScreen: () -> Void
    ) {
        guard launchRole.startsDeviceHardware else { return }
        startScreen()
    }

}

/// Default for launch at login (applied only once).
enum LaunchAtLoginDefault {
    /// Launch at login defaults to on: registered once on the first launch of a production build, after which only the user decides (including turning it off in System Settings).
    /// Development builds do not register automatically, to avoid writing packages in dist/ or DerivedData into login items.
    static func apply(_ loginItem: LoginItemController, defaults: UserDefaults) {
        #if !DEBUG
        guard !defaults.bool(forKey: AppPreferenceKeys.LaunchAtLogin.defaultApplied) else { return }
        defaults.set(true, forKey: AppPreferenceKeys.LaunchAtLogin.defaultApplied)
        do {
            try loginItem.setEnabled(true)
        } catch {
            SlashVibeLog.log("launch at login default failed: \(error.localizedDescription)", category: .ui, level: .warning)
        }
        #endif
    }
}
