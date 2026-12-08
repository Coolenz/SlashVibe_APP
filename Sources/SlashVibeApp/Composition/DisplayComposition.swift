import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceClient
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

/// The display side of the agent monitor: the monitor's snapshot becomes the device's dashboard, and what the user does on
/// the device goes back to the monitor.
///
/// One recipe for the product and for the display side's integration tests. It owns the joints of that flow, so a test cannot
/// wire them differently from the product: one monitor is both the snapshot source and the question write-back, the snapshot
/// builder is the product's, and the coordinator publishes to and listens on the current device endpoint only. Everything
/// else is passed through: the real device's ports, the simulated device, and what the other features hang on the display
/// (voice, keymap, TX power, token metrics, the host session) — those keep `DisplayCoordinator`'s own defaults, which stand
/// for a host without that feature; the product passes every one it has. Which endpoint is current is not decided here:
/// the assembly root connects the device-availability observer's endpoint stream to `deviceEndpoint`.
@MainActor
enum DisplayComposition {
    struct Result {
        /// The current device endpoint as the coordinator sees it: real device and simulated device are relayed through it.
        let deviceEndpoint: ActiveDeviceEndpoint
        let displayCoordinator: DisplayCoordinator
    }

    /// - Parameters:
    ///   - monitor: observed for the snapshot, and answered through when the user answers a question on the device.
    ///   - deviceEndpointStore: the endpoint registry the coordinator admits device events against.
    ///   - runtimePort, inputDiagnostics, pluginInput, projectionPort: the real device's ports; no device is connected while the simulated device is the current endpoint.
    ///   - simulatedDevice: nil when the host provides no simulated device.
    static func make(
        monitor: any AgentMonitorSnapshotSource & AgentMonitorQuestionPort,
        deviceEndpointStore: DeviceEndpointStore,
        runtimePort: any ScreenRuntimeTransport,
        inputDiagnostics: any ScreenInputDiagnosticsPort,
        pluginInput: any DevicePluginInputSource,
        projectionPort: any DisplayProjectionTransport,
        simulatedDevice: (any SimulatedEndpointLifecycle)?,
        voiceCoordinator: any DisplayVoiceStateSource,
        voiceInputHandler: (@MainActor (PhysicalControlEventKind, VoiceTarget, USBInputReport.OtherCandidate?) -> Void)? = nil,
        screenOtherDictation: (any DisplayOtherDictationPort)? = nil,
        undoCurrentInputHandler: @escaping @MainActor () -> Void = {},
        voiceInputResetHandler: @escaping @MainActor () -> Void = {},
        txBatteryHandler: @escaping @MainActor (USBTXBattery, EndpointBindingGeneration) -> Void = { _, _ in },
        tokenMetricsObservation: (any TokenMetricsStreamSource)? = nil,
        externalAppFocus: (any HostApplicationFocusPort)? = nil,
        jumpPort: (any JumpAnchorExecutionPort)? = nil,
        hostScrollPort: (any HostConversationScrollPort)? = nil,
        logHandler: (@Sendable (String, LogLevel) -> Void)? = nil,
        sessionOrdering: @escaping @MainActor () -> AgentSessionOrdering = { .default },
        keymap: (@MainActor () -> Keymap)? = nil,
        frontmostApplication: @escaping @MainActor () -> String? = { nil },
        keymapActionHandler: @escaping @MainActor (KeymapAction) -> Void = { _ in }
    ) -> Result {
        // The coordinator talks only to the "current device endpoint": real device and simulated device are relayed through it.
        let deviceEndpoint = ActiveDeviceEndpoint(
            transport: runtimePort,
            projectionPublisher: DeviceRuntimeIPCProjectionPublisher(transport: projectionPort),
            diagnostics: inputDiagnostics,
            pluginInput: pluginInput,
            simulated: simulatedDevice
        )
        let displayCoordinator = DisplayCoordinator(
            voiceCoordinator: voiceCoordinator,
            taskObservation: monitor,
            questionResponsePort: monitor,
            displayBuilder: DefaultDisplaySnapshotBuilder(),
            transport: deviceEndpoint,
            projectionPublisher: deviceEndpoint,
            endpointStore: deviceEndpointStore,
            voiceInputHandler: voiceInputHandler,
            screenOtherDictation: screenOtherDictation,
            undoCurrentInputHandler: undoCurrentInputHandler,
            voiceInputResetHandler: voiceInputResetHandler,
            txBatteryHandler: txBatteryHandler,
            tokenMetricsObservation: tokenMetricsObservation,
            externalAppFocus: externalAppFocus,
            jumpPort: jumpPort,
            hostScrollPort: hostScrollPort,
            logHandler: logHandler,
            sessionOrdering: sessionOrdering,
            keymap: keymap,
            frontmostApplication: frontmostApplication,
            keymapActionHandler: keymapActionHandler
        )
        return Result(deviceEndpoint: deviceEndpoint, displayCoordinator: displayCoordinator)
    }
}
