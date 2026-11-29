import Combine
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication
import Testing

@Suite
@MainActor
struct ScreenLEDCoordinatorTests {
    @Test func failedSetClearsConfirmedValueWithoutOptimisticSuccess() async throws {
        let port = LEDPortDouble()
        let coordinator = ScreenLEDCoordinator(port: port, endpoints: LEDEndpoints())
        coordinator.appear()
        try await ledCoordinatorEventually { await port.requests.count == 1 }
        await port.complete(.success(.init(enabled: false, bindingGeneration: .init(rawValue: 1))))
        try await ledCoordinatorEventually { coordinator.snapshot.state == .available }
        coordinator.setEnabled(true)
        try await ledCoordinatorEventually { await port.requests.count == 2 }
        #expect(coordinator.snapshot.state == .working)
        #expect(coordinator.snapshot.enabled == false)
        coordinator.setEnabled(false)
        #expect(await port.requests.count == 2)
        await port.complete(.failure(.timeout))
        try await ledCoordinatorEventually { coordinator.snapshot.state == .failed }
        #expect(coordinator.snapshot.enabled == nil)
        #expect(coordinator.snapshot.failure == .timeout)
        coordinator.disappear()
    }

    @Test func reconnectWhileVisibleReadsNewDeviceAndLeavingCancelsLateCommit() async throws {
        let port = LEDPortDouble()
        let endpoints = LEDEndpoints()
        let coordinator = ScreenLEDCoordinator(port: port, endpoints: endpoints)
        coordinator.appear()
        try await ledCoordinatorEventually { await port.requests.count == 1 }
        await port.complete(.success(.init(enabled: true, bindingGeneration: .init(rawValue: 1))))
        try await ledCoordinatorEventually { coordinator.snapshot.state == .available }
        endpoints.set(status: .disconnected)
        coordinator.connectionChanged()
        #expect(coordinator.snapshot.enabled == nil)
        endpoints.set(generation: 2)
        coordinator.connectionChanged()
        try await ledCoordinatorEventually { await port.requests.count == 2 }
        await port.complete(.success(.init(enabled: false, bindingGeneration: .init(rawValue: 2))))
        try await ledCoordinatorEventually { coordinator.snapshot.state == .available }
        #expect(coordinator.snapshot.enabled == false)
        coordinator.refresh()
        try await ledCoordinatorEventually { await port.requests.count == 3 }
        coordinator.disappear()
        await port.complete(.success(.init(enabled: true, bindingGeneration: .init(rawValue: 2))))
        await Task.yield()
        #expect(coordinator.snapshot.enabled != true)

        // A reply from another binding generation must not overwrite the state.
        let stalePort = LEDPortDouble()
        let staleEndpoints = LEDEndpoints()
        let staleCoordinator = ScreenLEDCoordinator(port: stalePort, endpoints: staleEndpoints)
        let stalePending = Task { await staleCoordinator.request(enabled: nil) }
        try await ledCoordinatorEventually { await stalePort.requests.count == 1 }
        staleEndpoints.set(generation: 2)
        staleCoordinator.connectionChanged()
        await stalePort.complete(.success(.init(enabled: true, bindingGeneration: .init(rawValue: 1))))
        await stalePending.value
        #expect(staleCoordinator.snapshot.enabled == nil)
        #expect(staleCoordinator.snapshot.state != .available)
    }

    @Test(arguments: [ScreenLEDError.busy, .unsupported, .disconnected, .deviceFailure("ESP_FAIL")])
    func errorsExposeUnavailableStateAndNoValue(error: ScreenLEDError) async throws {
        let port = LEDPortDouble()
        let coordinator = ScreenLEDCoordinator(port: port, endpoints: LEDEndpoints())
        let pending = Task { await coordinator.request(enabled: nil) }
        try await ledCoordinatorEventually { await port.requests.count == 1 }
        await port.complete(.failure(error))
        await pending.value
        #expect(coordinator.snapshot.failure == error)
        #expect(coordinator.snapshot.enabled == nil)
        #expect(coordinator.snapshot.state != .available)
    }
}

actor LEDPortDouble: ScreenLEDPort {
    private(set) var requests: [Bool?] = []
    private var continuation: CheckedContinuation<ScreenLEDObservation, Error>?

    func requestLED(enabled: Bool?) async throws -> ScreenLEDObservation {
        requests.append(enabled)
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func complete(_ result: Result<ScreenLEDObservation, ScreenLEDError>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}

@MainActor
private final class LEDEndpoints: DeviceEndpointSource {
    @Published var endpointRegistry = DeviceEndpointRegistry(endpoints: [
        DeviceEndpointStore.primaryScreenEndpointID: .init(
            descriptor: .init(logicalEndpointID: DeviceEndpointStore.primaryScreenEndpointID, role: .screen),
            bindingGeneration: .init(rawValue: 1), status: .ready
        )
    ])
    var endpointRegistryPublisher: AnyPublisher<DeviceEndpointRegistry, Never> { $endpointRegistry.eraseToAnyPublisher() }

    func set(status: DeviceEndpointStatus = .ready, generation: UInt64 = 1) {
        endpointRegistry = .init(endpoints: [DeviceEndpointStore.primaryScreenEndpointID: .init(
            descriptor: .init(logicalEndpointID: DeviceEndpointStore.primaryScreenEndpointID, role: .screen),
            bindingGeneration: .init(rawValue: generation), status: status
        )])
    }
}

@MainActor
private func ledCoordinatorEventually(_ condition: @escaping @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw ScreenLEDError.timeout
}
