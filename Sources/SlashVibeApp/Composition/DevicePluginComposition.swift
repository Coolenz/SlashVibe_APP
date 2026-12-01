import Foundation
import SlashVibeApplication
import SlashVibeDeviceClient
import SlashVibeDomain
import SlashVibeInfrastructure

/// Third-party plugin assembly (ADR 0007 onboarding surface + configuration surface; visibility in the Settings "Plugins" section and in logs).
/// The plugin lifecycle is not tied to the embedded hardware gate — plugins do not depend on the device being in the loop; the display surface is forwarded through the device runtime
/// IPC, and when the simulated device takes over the device service it is replaced by its display surface; the ready edge of the device endpoint drives the two device
/// services to each reclaim or restore capability.
@MainActor
enum DevicePluginComposition {
    /// Assembly result of the third-party plugin subsystem. The call order of startup and exit belongs here: the assembler calls only start, stop, and
    /// deviceLeaving, and the dependency order among services is not exposed.
    struct Result {
        let coordinator: DevicePluginCoordinator
        let display: DevicePluginDisplayCoordinator
        let micAccess: DeviceMicAccessCoordinator
        /// One dispatcher per microphone source.
        let micFanouts: [DeviceMicStreamFanout]
        let micIngress: DeviceMicPluginIngress
        let availability: DeviceServiceAvailabilityObserver
        /// Management-page resource differ: driven per beat while the page is visible, with no background polling.
        let resources: DevicePluginResourceUsageTracker

        /// Device services subscribe first, orchestration finally starts the connection server and registers plugins: connection events are not replayed, so a late-subscribing
        /// service does not receive connection closes that happened before it subscribed.
        func start() async {
            for fanout in micFanouts {
                await fanout.start()
            }
            await display.start()
            await micIngress.start()
            await availability.start()
            await coordinator.start()
        }

        /// On exit, before gate deactivation and device runtime shutdown: gate deactivation stops the device display runtime, and releasing the on-screen content must
        /// reach the device via IPC before the link closes. On-screen content stops before orchestration: the display session's final state hostStopping
        /// must be delivered before the plugin process stops (plugin-link-v1 "Connection and handshake").
        func stop() async {
            await availability.stop()
            await display.stop()
            await micIngress.stop()
            await coordinator.stop()
        }

        /// Called before the display runtime is deactivated (sign-out deactivation; plugins keep running): releasing the device slot session hands the picture back to the dashboard through the device link,
        /// which cannot deliver once the link is closed. Exit does not go through here but through stop: the final state must be hostStopping.
        func deviceLeaving() async {
            await display.handleDeviceLeaving()
        }
    }

    /// - Parameters:
    ///   - deviceMicrophone: the real device's device microphone, taking the device's UAC2 microphone, outputting fixed 16 kHz mono
    ///     linear16 (the subscription format of plugin-link-v1 "Audio channels").
    ///   - simulatedAudio: the simulated device's microphone and speaker; nil when the host does not provide a simulated device.
    ///   - simulatedDisplaySink: the simulated device's display surface; the simulated device is notified on stream entry and exit.
    ///   - systemMicAudioInputSource: the capture source for `systemMic`, taking the Mac's current default input, in the same format as above.
    ///   - isSystemInputAvailable: whether the Mac has a default input device; when it does not, `systemMic` subscription requests get a business rejection.
    ///   - isMicrophonePermissionGranted: whether the host holds microphone authorization; when it does not, subscription requests for both sources get a business rejection.
    static func make(deviceRuntime: DeviceRuntimeIPCClient,
                     deviceMicrophone: any AudioInputSource,
                     simulatedAudio: SimulatedDeviceAudio?,
                     simulatedDisplaySink: SimulatedDeviceDisplaySink,
                     systemMicAudioInputSource: any AudioInputSource,
                     isSystemInputAvailable: @escaping @Sendable () -> Bool,
                     isMicrophonePermissionGranted: @escaping @Sendable () -> Bool,
                     language: String) -> Result {
        let log: @Sendable (String, LogLevel) -> Void = { message, level in
            SlashVibeLog.log(message, category: .devicePlugin, level: level)
        }
        let displaySink = DeviceRuntimeIPCPluginDisplaySink(
            transport: deviceRuntime.pluginDisplay,
            log: { message in
                log(message, .debug)
            })
        let linkServer = DevicePluginLinkServer()
        let micAccess = DeviceMicAccessCoordinator(logHandler: log)
        // The device's audio follows the endpoint (ADR 0008 decision 11): for the real device it is its UAC microphone and speaker,
        // for the simulated device it is the input and output devices the user selected.
        let deviceAudio = ActiveDeviceAudio(
            physicalMicrophone: deviceMicrophone,
            physicalSpeaker: UACSpeakerOutput(volumeProvider: {
                SpeakerVolume.gain(from: .standard)
            }),
            simulatedMicrophone: simulatedAudio?.makeMicrophone(outputSampleRateProvider: { 16_000 }),
            simulatedSpeaker: simulatedAudio?.speaker)
        let coordinator = DevicePluginCoordinator(
            manifestSource: DevicePluginManifestReader(),
            processHost: DevicePluginProcessHost(),
            linkServer: linkServer,
            configStore: DevicePluginConfigStore(),
            enablementStore: DevicePluginEnablementStore(),
            installer: DevicePluginPackageInstaller(),
            engineResolver: DevicePluginEngineResolver(),
            // Stop auto-restart after 5 consecutive crashes; if still not ready 15 seconds after birth, it is judged a startup failure.
            configuration: DevicePluginCoordinator.Configuration(crashLimit: 5, readyTimeoutSeconds: 15),
            dataDirectory: { pluginID in preparedDataDirectory(pluginID: pluginID, log: log) },
            language: language,
            logHandler: log)
        let display = DevicePluginDisplayCoordinator(
            linkServer: linkServer,
            displaySink: displaySink,
            speakerSink: deviceAudio,
            logicalDisplaySink: LogicalPluginDisplaySink(),
            viewRenderer: AppKitDevicePluginViewRenderer(),
            packageRoot: { pluginID in await coordinator.pluginDirectory(pluginID) },
            nameCardCaption: { AppCopy.pluginsNameCardCaption },
            logHandler: log)
        // The device microphone follows the endpoint (ADR 0008 decision 11): the real device's UAC microphone is usable as soon as it is in the loop;
        // while the simulated device has taken over, the Mac default input supplies the source. The closure is created before the observer and reads it through a holder box.
        let availabilityBox = AvailabilityObserverBox()
        let micIngress = DeviceMicPluginIngress(
            linkServer: linkServer,
            micAccess: micAccess,
            // The device microphone follows the endpoint: for the real device, whether the UAC microphone is in the loop; for the simulated device, whether the selected input device is still present.
            isDeviceMicrophoneAvailable: {
                guard let observer = availabilityBox.current else { return false }
                if await observer.isSimulatorEndpointActive() { return simulatedAudio?.isMicrophoneAvailable ?? false }
                return SlashVibeUACDeviceCatalog.slashVibeUACDevice() != nil
            },
            isSystemInputAvailable: isSystemInputAvailable,
            isMicrophonePermissionGranted: isMicrophonePermissionGranted,
            logHandler: log)
        let availability = DeviceServiceAvailabilityObserver(
            connectionStates: deviceRuntime.runtime.connectionStates,
            display: display,
            micIngress: micIngress,
            physicalDisplaySink: displaySink,
            simulatorDisplaySink: simulatedDisplaySink)
        availabilityBox.store(availability)
        Task { await deviceAudio.follow(availability.makeEndpointStream()) }
        let micFanouts = [
            DeviceMicStreamFanout(
                origin: .deviceMic,
                micAccess: micAccess,
                linkServer: linkServer,
                audioInputSource: deviceAudio,
                logHandler: log),
            DeviceMicStreamFanout(
                origin: .systemMic,
                micAccess: micAccess,
                linkServer: linkServer,
                audioInputSource: systemMicAudioInputSource,
                logHandler: log),
        ]
        observeDisplayChannel(deviceRuntime: deviceRuntime, display: display)
        forwardDisplayCandidates(coordinator: coordinator, display: display)
        forwardPreviewFrames(display: display)
        let resources = DevicePluginResourceUsageTracker(
            source: DevicePluginProcResourceSampler(),
            // The logical core count is a host environment fact, injected by assembly (basis for CPU% conversion).
            activeProcessorCount: ProcessInfo.processInfo.activeProcessorCount)
        return Result(
            coordinator: coordinator,
            display: display,
            micAccess: micAccess,
            micFanouts: micFanouts,
            micIngress: micIngress,
            availability: availability,
            resources: resources)
    }

    /// Plugin data directory (0700). When the directory cannot be created it is not delivered, and the plugin is treated as having no data directory.
    nonisolated private static func preparedDataDirectory(
        pluginID: String, log: @Sendable (String, LogLevel) -> Void
    ) -> String? {
        let directory = DevicePluginPaths.dataDirectoryURL(pluginID: pluginID)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            log("plugin.data directory failed id=\(pluginID) error=\(error)", .error)
            return nil
        }
        return directory.path
    }

    /// Device keys and joystick during streaming → screen display service routing: received by the holder plugin and dropped while there is no session.
    /// The stream comes from the current device endpoint; real device and simulated device share the same path. The composition root calls this after the endpoint and the screen display service are both ready.
    static func routePluginInputEvents(
        endpoint: ActiveDeviceEndpoint,
        display: DevicePluginDisplayCoordinator
    ) {
        let events = endpoint.pluginInputEvents
        Task { [weak display] in
            for await event in events {
                await display?.deliverDeviceInput(event)
            }
        }
    }

    /// Device display channel → screen display service. The channel is derived by the device runtime from the device's display mode, and the IPC payload is the Domain shape.
    private static func observeDisplayChannel(
        deviceRuntime: DeviceRuntimeIPCClient,
        display: DevicePluginDisplayCoordinator
    ) {
        Task { [weak display] in
            for await channel in deviceRuntime.displayChannelStates {
                await display?.handleDisplayChannel(channel)
            }
        }
    }

    /// KEY4 press edge → screen display service switches display source: built-in source → plugin 1 → … → built-in source.
    /// KEY4 is one kind of device input event and goes through the same inbound stream as host keys, except that the host consumes it itself. The inbound stream comes from
    /// the current device endpoint: the simulated device's key 4 takes the same path as the real device. The composition root calls this after the endpoint and the screen display service are both ready.
    static func routeSourceSwitchRequests(
        endpoint: ActiveDeviceEndpoint,
        display: DevicePluginDisplayCoordinator
    ) {
        let events = endpoint.inboundEvents
        Task { [weak display] in
            for await observation in events {
                guard case .sourceSwitchRequested = observation.event else { continue }
                await display?.selectNextSource()
            }
        }
    }

    /// Plugin orchestration snapshot change → screen display service's KEY4 candidates (enabled plugins that can take over the device screen, sorted by display name).
    private static func forwardDisplayCandidates(
        coordinator: DevicePluginCoordinator,
        display: DevicePluginDisplayCoordinator
    ) {
        Task { [weak display] in
            let stream = await coordinator.makeSnapshotStream()
            for await _ in stream {
                let candidates = await coordinator.displayCandidates()
                await display?.updateCandidates(candidates)
            }
        }
    }

    /// The screen display service's preview frame (the same JPEG handed to the device link) → plugin management preview store.
    private static func forwardPreviewFrames(display: DevicePluginDisplayCoordinator) {
        let frames = display.previewFrames
        Task { @MainActor [weak store = PluginScreenPreviewStore.shared] in
            for await frame in frames {
                store?.offer(frame)
            }
        }
    }
}

/// A bridge for closures created before the observer: the composition root backfills it after creating the observer, and the availability closure reads the current endpoint through it.
private final class AvailabilityObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var observer: DeviceServiceAvailabilityObserver?

    func store(_ observer: DeviceServiceAvailabilityObserver) {
        lock.lock()
        self.observer = observer
        lock.unlock()
    }

    var current: DeviceServiceAvailabilityObserver? {
        lock.lock()
        defer { lock.unlock() }
        return observer
    }
}
