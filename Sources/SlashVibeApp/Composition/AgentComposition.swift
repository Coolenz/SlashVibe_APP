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
        let keymapCoordinator: KeymapCoordinator
        /// The Agent monitoring assembly: the shared runtime objects and one registration per agent.
        let monitor: AgentMonitorComposition.Result
        /// The monitoring runtime and the Island that reads it.
        let monitorRuntime: AgentMonitoringRuntimeComposition.Result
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
        let monitor = AgentMonitorComposition.make(
            providerTokenUsageReader: providerTokenUsageReader,
            usageStatsStore: usageStatsStore
        )
        let monitorRuntime = AgentMonitoringRuntimeComposition.make(monitor)

        let snapshotBuilder = DefaultDisplaySnapshotBuilder()
        let projectionPublisher = DeviceRuntimeIPCProjectionPublisher(transport: projectionPort)
        // The coordinator talks only to the "current device endpoint": real device and simulated device are relayed through it.
        let deviceEndpoint = ActiveDeviceEndpoint(
            transport: runtimePort, projectionPublisher: projectionPublisher, diagnostics: inputDiagnostics,
            pluginInput: pluginInput, simulated: simulatedDevice)
        #if DEBUG
        // Debug builds: the device's debug keys from standard input, when the environment asks for them (the end-to-end run).
        DebugDeviceInputComposition.startIfEnabled(endpoint: deviceEndpoint)
        #endif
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
            taskObservation: monitor.coordinator,
            questionResponsePort: monitor.coordinator,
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
            tokenMetricsObservation: monitor.tokenMetrics,
            externalAppFocus: DeviceHostApplicationFocusAdapter(),
            jumpPort: DeviceHostSessionJumpAdapter(
                otherHosts: monitor.jumpExecutor, claudeGuiSessionID: monitor.claudeGuiSessionID),
            hostScrollPort: HostConversationScrollRouter(
                codex: CodexConversationScrollAdapter(), claude: monitor.claudeScroll),
            logHandler: { message, level in
                SlashVibeLog.log(message, category: .display, level: level)
            },
            sessionOrdering: {
                AppPreferenceStore.current.string(forKey: AppPreferenceKeys.AgentSessions.ordering)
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
                    guard AppPreferenceStore.current.object(forKey: key) != nil else {
                        return AppPreferenceKeys.DeviceScreen.defaultBrightness
                    }
                    let stored = AppPreferenceStore.current.integer(forKey: key)
                    return UInt8(min(max(stored, 20), 100))
                },
                persist: { AppPreferenceStore.current.set(Int($0), forKey: AppPreferenceKeys.DeviceScreen.brightness) }),
            legacyHostGainBasisPoints: {
                UInt16((SpeakerVolume.gain(from: AppPreferenceStore.current) *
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
            keymapCoordinator: keymapCoordinator,
            monitor: monitor,
            monitorRuntime: monitorRuntime
        )
    }
}
