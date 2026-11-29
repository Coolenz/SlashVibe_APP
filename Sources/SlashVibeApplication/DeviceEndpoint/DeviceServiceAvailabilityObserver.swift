import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Device availability: the device endpoint's ready edge belongs here. Leaving ready makes the two device services each reclaim their capabilities
/// (ADR 0008 decision 8 — system-level events take priority over display occupancy and microphone subscriptions); returning to ready lets the display service
/// continue sessions, yield the inspection surface session to the device, and promptly guide holders to re-request. The held state does not disturb sessions:
/// after recovery the plugin's new displayStart goes through re-authorization.
/// Device endpoint mutual exclusion (ADR 0008 "device endpoint mutual exclusion" decision): only one endpoint takes over the device services at a time. An endpoint
/// change first goes through the unavailable edge — the device slot's session is released on the display surface it was opened on — and then
/// becomes ready with the new endpoint's display surface; a display source selected on one endpoint does not belong to another endpoint and is reset before the ready edge.
public actor DeviceServiceAvailabilityObserver {
    /// The device endpoint that takes over the device services.
    public enum Endpoint: Equatable, Sendable {
        case physicalDevice
        case simulator
    }

    /// Endpoint priority: a ready real device wins; otherwise a present simulated device; with neither, no endpoint takes over.
    public static func activeEndpoint(physicalDeviceReady: Bool, simulatorPresent: Bool) -> Endpoint? {
        if physicalDeviceReady { return .physicalDevice }
        if simulatorPresent { return .simulator }
        return nil
    }

    private let connectionStates: AsyncStream<ScreenConnectionState>
    private let display: DevicePluginDisplayCoordinator
    private let micIngress: DeviceMicPluginIngress
    /// The display surfaces of the two endpoints, wired separately: the ready edge hands the corresponding one to the display service.
    private let physicalDisplaySink: any DevicePluginDisplaySinkPort
    /// Display surface of the simulated device endpoint; nil = this host does not provide a simulated device.
    private let simulatorDisplaySink: (any DevicePluginDisplaySinkPort)?
    private var physicalDeviceReady = false
    private var simulatorPresent = false
    private var activeEndpoint: Endpoint?
    /// The endpoint that last took over the device services: the selected source is reset only if it differs from the endpoint about to become ready.
    private var lastActiveEndpoint: Endpoint?
    private var tasks: [Task<Void, Never>] = []
    private var endpointContinuations: [UUID: AsyncStream<Endpoint?>.Continuation] = [:]

    public init(
        connectionStates: AsyncStream<ScreenConnectionState>,
        display: DevicePluginDisplayCoordinator,
        micIngress: DeviceMicPluginIngress,
        physicalDisplaySink: any DevicePluginDisplaySinkPort,
        simulatorDisplaySink: (any DevicePluginDisplaySinkPort)? = nil
    ) {
        self.connectionStates = connectionStates
        self.display = display
        self.micIngress = micIngress
        self.physicalDisplaySink = physicalDisplaySink
        self.simulatorDisplaySink = simulatorDisplaySink
    }

    public func start() {
        guard tasks.isEmpty else { return }
        let states = connectionStates
        tasks.append(Task { [weak self] in
            for await state in states {
                let ready = state.phase == .ready
                await self?.setPhysicalDeviceReady(ready)
            }
        })
        // A simulated device may be present before this point: arbitrate once more from the recorded facts.
        tasks.append(Task { [weak self] in
            await self?.applyActiveEndpoint()
        })
    }

    public func stop() {
        for task in tasks {
            task.cancel()
        }
        tasks.removeAll()
        for continuation in endpointContinuations.values {
            continuation.finish()
        }
        endpointContinuations.removeAll()
    }

    /// Whether a simulated device is present (fed in by the composition root). A host where it is present but has no display surface does not treat it as an endpoint.
    public func setSimulatorPresent(_ present: Bool) async {
        guard present != simulatorPresent else { return }
        simulatorPresent = present
        await applyActiveEndpoint()
    }

    /// Creates an endpoint subscription stream with its own buffer; a new subscriber immediately receives the current endpoint.
    public func makeEndpointStream() -> AsyncStream<Endpoint?> {
        let id = UUID()
        let initial = activeEndpoint
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            endpointContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEndpointContinuation(id) }
            }
            continuation.yield(initial)
        }
    }

    private func removeEndpointContinuation(_ id: UUID) {
        endpointContinuations.removeValue(forKey: id)
    }

    /// Whether the simulated device is the current device endpoint. The plugin's deviceMic subscription decision uses it to follow the endpoint (ADR 0008 decision 11).
    public func isSimulatorEndpointActive() -> Bool {
        activeEndpoint == .simulator
    }

    private func setPhysicalDeviceReady(_ ready: Bool) async {
        guard ready != physicalDeviceReady else { return }
        physicalDeviceReady = ready
        await applyActiveEndpoint()
    }

    private func applyActiveEndpoint() async {
        let next = Self.activeEndpoint(
            physicalDeviceReady: physicalDeviceReady,
            simulatorPresent: simulatorPresent && simulatorDisplaySink != nil)
        guard next != activeEndpoint else { return }
        if activeEndpoint != nil {
            await display.handleDeviceUnavailable()
            await micIngress.handleDeviceUnavailable()
        }
        if let next, let lastActiveEndpoint, lastActiveEndpoint != next {
            await display.resetSelection()
        }
        activeEndpoint = next
        if let next {
            lastActiveEndpoint = next
        }
        // The selected source has been reset before the endpoint is published: a subscriber seeing an endpoint takeover finds no selection from the old endpoint.
        publish()
        guard let next else { return }
        switch next {
        case .physicalDevice:
            await display.handleDeviceAvailable(sink: physicalDisplaySink, reportsDisplayChannel: true)
        case .simulator:
            // The simulated device's display surface does not report a channel: its screen is drawn by the host itself, and `shown` takes the host's decided value.
            await display.handleDeviceAvailable(sink: simulatorDisplaySink, reportsDisplayChannel: false)
        }
    }

    private func publish() {
        for continuation in endpointContinuations.values {
            continuation.yield(activeEndpoint)
        }
    }
}
