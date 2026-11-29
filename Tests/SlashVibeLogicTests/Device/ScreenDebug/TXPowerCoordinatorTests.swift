import Combine
import Foundation
import SlashVibeDomain
@testable import SlashVibeApplication
@testable import SlashVibeInfrastructure
import Testing
@testable import SlashVibeDeviceProtocols

@Suite
@MainActor
struct TXPowerCoordinatorTests {
    @Test
    func controllerCommunicationRequiresFreshSampleAndCurrentScreenBinding() {
        let clock = PowerClock()
        let endpoints = PowerEndpoints()
        let coordinator = TXPowerCoordinator(reader: PowerPort(), endpoints: endpoints, now: { clock.instant })
        coordinator.receive(battery(age: 14_000), bindingGeneration: .init(rawValue: 1))
        #expect(coordinator.hasVerifiedDeviceCommunication)
        // Do not wait for the deferred endpoint publication to clear the battery.
        endpoints.endpointRegistry = .init(endpoints: [DeviceEndpointStore.primaryScreenEndpointID: endpoint(generation: 2)])
        #expect(!coordinator.hasVerifiedDeviceCommunication)
        coordinator.receive(battery(age: 14_000), bindingGeneration: .init(rawValue: 2))
        #expect(coordinator.hasVerifiedDeviceCommunication)
        endpoints.endpointRegistry = .init(endpoints: [DeviceEndpointStore.primaryScreenEndpointID: endpoint(status: .disconnected, generation: 2)])
        #expect(!coordinator.hasVerifiedDeviceCommunication)

        let expiryClock = PowerClock()
        let expiring = makeCoordinator(clock: expiryClock)
        expiring.receive(battery(age: 14_000), bindingGeneration: .init(rawValue: 1))
        #expect(expiring.hasVerifiedDeviceCommunication)
        expiryClock.advance(.seconds(1))
        #expect(!expiring.hasVerifiedDeviceCommunication)
        expiring.expireIfNeeded()
        expiring.receive(battery(), bindingGeneration: .init(rawValue: 1))
        #expect(expiring.hasVerifiedDeviceCommunication)
    }
    /// The Dashboard indicator renders "—" for a nil level; unread or rejected
    /// samples must never surface a placeholder 0%.
    @Test
    func missingOrRejectedSamplesCarryNoPercentage() {
        let coordinator = makeCoordinator(clock: PowerClock())
        #expect(coordinator.snapshot.state == .unknown)
        #expect(coordinator.snapshot.power == nil)
        coordinator.receive(battery(freshness: .noSample), bindingGeneration: .init(rawValue: 1))
        #expect(coordinator.snapshot.state == .unavailable)
        #expect(coordinator.snapshot.power == nil)
        coordinator.receive(battery(isValid: false), bindingGeneration: .init(rawValue: 1))
        #expect(coordinator.snapshot.state == .invalid)
        #expect(coordinator.snapshot.power == nil)

        let staleCoordinator = makeCoordinator(clock: PowerClock())
        staleCoordinator.receive(battery(), bindingGeneration: .init(rawValue: 1))
        staleCoordinator.receive(
            battery(age: 15_001, freshness: .stale), bindingGeneration: .init(rawValue: 1))
        #expect(staleCoordinator.snapshot.state == .stale)
        #expect(staleCoordinator.snapshot.power == nil)
    }
    @Test
    func announcementsUpdateWithoutAReadAndRejectOtherBindings() {
        let clock = PowerClock()
        let coordinator = makeCoordinator(clock: clock)
        coordinator.receive(battery(age: 14_000), bindingGeneration: .init(rawValue: 1))
        #expect(coordinator.snapshot.power?.percent == 42)
        coordinator.receive(battery(percent: 90, age: 14_000), bindingGeneration: .init(rawValue: 2))
        #expect(coordinator.snapshot.power?.percent == 42)
        clock.advance(.seconds(1))
        coordinator.expireIfNeeded()
        #expect(coordinator.snapshot.state == .stale)
    }

    @Test
    func aBindingThatJustBecameReadyIsReadOnce() async {
        let clock = PowerClock()
        let port = PowerPort { reading(percent: 77) }
        let coordinator = makeCoordinator(clock: clock, port: port)

        coordinator.connectionChanged(endpoint())

        for _ in 0..<500 where coordinator.snapshot.state != .available { await Task.yield() }
        #expect(coordinator.snapshot.power?.percent == 77)
        coordinator.connectionChanged(endpoint())
        #expect(port.readCount == 1)
    }

    @Test(.bug(id: "simulated-endpoint-triggers-tx-battery-read",
               "After a simulated device becomes the Screen endpoint, the battery coordinator reads battery from the real device's debug port and the home page reports \"Check the controller\""))
    func aSimulatedScreenEndpointIsNeverRead() async {
        let clock = PowerClock()
        let port = PowerPort { reading(percent: 77) }
        let coordinator = TXPowerCoordinator(
            reader: port, endpoints: PowerEndpoints(), isSimulatedEndpoint: { true }, now: { clock.instant })

        coordinator.connectionChanged(endpoint())
        await coordinator.refresh()

        #expect(port.readCount == 0)
        #expect(coordinator.snapshot.state == .unavailable)
    }

    @Test
    func aLateReadCannotOverwriteANewerAnnouncement() async {
        let clock = PowerClock()
        let gate = PowerQueryGate()
        let coordinator = makeCoordinator(
            clock: clock, port: PowerPort { await gate.wait(); return reading(percent: 10) })
        let task = Task { await coordinator.load() }
        while !(await gate.started) { await Task.yield() }
        coordinator.receive(battery(percent: 90), bindingGeneration: .init(rawValue: 1))
        await gate.release()
        await task.value
        #expect(coordinator.snapshot.power?.percent == 90)
    }

    @Test
    func disconnectAndRebindClearCachedSamples() {
        let clock = PowerClock()
        let coordinator = makeCoordinator(clock: clock, port: PowerPort { reading(generation: 9) })
        coordinator.connectionChanged(endpoint())
        coordinator.ingest(battery(), receivedAt: clock.instant)
        coordinator.connectionChanged(endpoint(status: .disconnected))
        #expect(coordinator.snapshot.state == .disconnected)
        #expect(coordinator.snapshot.power == nil)
        coordinator.ingest(battery(), receivedAt: clock.instant)
        coordinator.connectionChanged(endpoint(generation: 2))
        #expect(coordinator.snapshot.state == .unknown)
        #expect(coordinator.snapshot.power == nil)
    }

    @Test(arguments: [
        (ScreenDebugCommandError.runtimeSuspended, TXPowerSnapshot.State.paused),
        (.unavailable, .disconnected),
        (.unsupportedCapability, .unavailable),
        (.failed("timeout"), .queryFailed),
    ])
    func failedReadsClearPreviousSamples(error: ScreenDebugCommandError, state: TXPowerSnapshot.State) async {
        let clock = PowerClock()
        let coordinator = makeCoordinator(clock: clock, port: PowerPort { throw error })
        coordinator.ingest(battery(), receivedAt: clock.instant)
        await coordinator.refresh()
        #expect(coordinator.snapshot.power == nil)
        #expect(coordinator.snapshot.state == state)
    }

    @Test
    func aCancelledReadCannotPublishLateData() async {
        let clock = PowerClock()
        let gate = PowerQueryGate()
        let coordinator = makeCoordinator(
            clock: clock, port: PowerPort { await gate.wait(); return reading() })
        let task = Task { await coordinator.refresh() }
        while !(await gate.started) { await Task.yield() }
        task.cancel()
        await gate.release()
        await task.value
        #expect(coordinator.snapshot.state == .unknown)
    }

    @Test
    func aReadFromThePreviousBindingIsRejected() async {
        let clock = PowerClock()
        let coordinator = makeCoordinator(clock: clock, port: PowerPort { reading(generation: 2) })
        await coordinator.refresh()
        #expect(coordinator.snapshot.power == nil)
    }
}

/// 15 seconds is the time window after which the device deems a sample stale.
private func battery(
    percent: UInt8 = 42,
    age: UInt32 = 0,
    isValid: Bool = true,
    freshness: USBTXBattery.Freshness = .fresh
) -> USBTXBattery {
    USBTXBattery(
        freshness: freshness,
        isValid: isValid,
        percent: isValid ? percent : nil,
        isCharging: true,
        hasExternalPower: true,
        ageMilliseconds: freshness == .noSample ? nil : age
    )
}

private func reading(percent: UInt8 = 42, generation: UInt64 = 1) -> TXBatteryObservation {
    .init(battery: battery(percent: percent), bindingGeneration: .init(rawValue: generation))
}

@MainActor
private func endpoint(status: DeviceEndpointStatus = .ready, generation: UInt64 = 1) -> DeviceEndpointSnapshot {
    .init(descriptor: .init(logicalEndpointID: DeviceEndpointStore.primaryScreenEndpointID, role: .screen),
          bindingGeneration: .init(rawValue: generation), status: status)
}

@MainActor
private final class PowerEndpoints: DeviceEndpointSource {
    @Published var endpointRegistry = DeviceEndpointRegistry(endpoints: [DeviceEndpointStore.primaryScreenEndpointID: endpoint()])
    var endpointRegistryPublisher: AnyPublisher<DeviceEndpointRegistry, Never> { $endpointRegistry.eraseToAnyPublisher() }
}

@MainActor
private final class PowerClock {
    var instant = ContinuousClock.now
    func advance(_ duration: Duration) { instant = instant.advanced(by: duration) }
}

private final class PowerPort: TXBatterySource, @unchecked Sendable {
    private let lock = NSLock()
    private let read: @Sendable () async throws -> TXBatteryObservation
    private var storedReadCount = 0

    var readCount: Int { lock.withLock { storedReadCount } }

    init(_ read: @escaping @Sendable () async throws -> TXBatteryObservation = { reading() }) { self.read = read }

    func readTXBattery() async throws -> TXBatteryObservation {
        lock.withLock { storedReadCount += 1 }
        return try await read()
    }
}

@MainActor
private func makeCoordinator(clock: PowerClock, port: PowerPort = PowerPort()) -> TXPowerCoordinator {
    TXPowerCoordinator(reader: port, endpoints: PowerEndpoints(), now: { clock.instant })
}

actor PowerQueryGate {
    var started = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}
