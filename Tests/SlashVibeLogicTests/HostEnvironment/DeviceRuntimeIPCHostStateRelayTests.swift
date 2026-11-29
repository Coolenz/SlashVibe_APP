import Foundation
import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceClient

@Suite
@MainActor
struct DeviceRuntimeIPCHostStateRelayTests {
    @Test
    func onlyLatestStateIsSentWhenConnectionBecomesReady() async throws {
        let (states, continuation) = AsyncStream.makeStream(
            of: ScreenConnectionState.self, bufferingPolicy: .bufferingNewest(16))
        let recorder = HostDisplayStateRecorder()
        let relay = DeviceRuntimeIPCHostStateRelay(connectionStates: states, send: recorder.send)
        relay.start()
        relay.update(.awake)
        relay.update(.asleep)
        relay.update(.awake)
        continuation.yield(ready(1))
        try await waitUntil { recorder.deliveries.count == 1 }
        #expect(recorder.deliveries.map(\.state) == [.awake])
        relay.update(.awake)
        relay.update(.asleep)
        try await waitUntil { recorder.deliveries.count == 2 }
        continuation.yield(.disconnected)
        continuation.yield(ready(2))
        try await waitUntil { recorder.deliveries.count == 3 }
        #expect(recorder.deliveries.map(\.state) == [.awake, .asleep, .asleep])
        #expect(recorder.deliveries.map(\.generation.rawValue) == [1, 1, 2])
        relay.stop()
        continuation.finish()
    }

    @Test
    func inFlightChangesAreCoalescedAndNeverSentConcurrently() async throws {
        let (states, continuation) = AsyncStream.makeStream(
            of: ScreenConnectionState.self, bufferingPolicy: .bufferingNewest(16))
        let recorder = HostDisplayStateRecorder()
        recorder.holdFirst = true
        let relay = DeviceRuntimeIPCHostStateRelay(connectionStates: states, send: recorder.send)
        relay.start()
        relay.update(.awake)
        continuation.yield(ready(1))
        try await waitUntil { recorder.resumeSend != nil }
        relay.update(.asleep)
        relay.update(.awake)
        relay.update(.asleep)
        #expect(recorder.deliveries.count == 1)
        recorder.resumeSend?.resume()
        recorder.resumeSend = nil
        try await waitUntil { recorder.deliveries.count == 2 }
        #expect(recorder.deliveries.map(\.state) == [.awake, .asleep])
        #expect(recorder.maximumConcurrent == 1)
        relay.stop()
        relay.update(.awake)
        continuation.yield(ready(2))
        for _ in 0..<10 { await Task.yield() }
        #expect(recorder.deliveries.count == 2)
        continuation.finish()
    }

    /// The device-side CDCTransportError crosses the wire with its case name as domainTag (DeviceRuntimeIPCGlue "Domain error forwarding").
    private func deviceTransportError(_ tag: String, detail: String? = nil) -> DeviceRuntimeIPCConnectionError {
        .ipc(code: "domainError", domainTag: tag, detail: detail ?? tag)
    }

    @Test
    func retryBudgetIsBoundedAndFreshReadyCanResynchronizeTheSameGeneration() async throws {
        let (states, continuation) = AsyncStream.makeStream(
            of: ScreenConnectionState.self, bufferingPolicy: .bufferingNewest(16))
        let recorder = HostDisplayStateRecorder()
        recorder.deviceState = .asleep
        recorder.error = deviceTransportError("runtimeSuspended")
        let clock = ManualSleepClock()
        let relay = DeviceRuntimeIPCHostStateRelay(connectionStates: states, sleepClock: clock,
            retryDelays: [.seconds(1), .seconds(2)], send: recorder.send)
        defer { relay.stop(); continuation.finish(); Task { await clock.advanceAll() } }
        relay.start()
        relay.update(.awake)
        continuation.yield(ready(1))
        for count in 1...2 {
            try await waitUntil { await clock.requestedDurations.count == count }
            await clock.advanceFirst()
        }
        try await waitUntil { recorder.deliveries.count == 3 }
        for _ in 0..<10 { await Task.yield() }
        #expect(await clock.requestedDurations.count == 2)
        #expect(recorder.deviceState == .asleep)
        recorder.error = nil
        continuation.yield(ready(1))
        try await waitUntil { recorder.deviceState == .awake }
        #expect(recorder.deliveries.count == 4)
    }

    @Test
    func failureOutsideTheRetryWindowBlocksUntilTheSessionIsReadyAgain() async throws {
        let (states, continuation) = AsyncStream.makeStream(
            of: ScreenConnectionState.self, bufferingPolicy: .bufferingNewest(16))
        let recorder = HostDisplayStateRecorder()
        recorder.error = .connectFailed(ENOENT)
        let clock = ManualSleepClock()
        let relay = DeviceRuntimeIPCHostStateRelay(connectionStates: states, sleepClock: clock,
            retryDelays: [.seconds(1)], send: recorder.send)
        defer { relay.stop(); continuation.finish(); Task { await clock.advanceAll() } }
        relay.start()
        relay.update(.awake)
        continuation.yield(ready(1))
        try await waitUntil { recorder.deliveries.count == 1 }
        for _ in 0..<10 { await Task.yield() }
        #expect(await clock.requestedDurations.isEmpty)
        #expect(recorder.deliveries.count == 1)
        recorder.error = nil
        continuation.yield(ready(1))
        try await waitUntil { recorder.deliveries.count == 2 }
        #expect(recorder.deliveries.map(\.state) == [.awake, .awake])
    }

    private func ready(_ generation: UInt64) -> ScreenConnectionState {
        ScreenConnectionState(phase: .ready,
            bindingGeneration: EndpointBindingGeneration(rawValue: generation))
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !(await condition()), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await condition())
    }
}

@MainActor
private final class HostDisplayStateRecorder {
    struct Delivery { let state: HostDisplayPowerState; let generation: EndpointBindingGeneration }
    var deliveries: [Delivery] = []
    var error: DeviceRuntimeIPCConnectionError?
    var failures: [DeviceRuntimeIPCConnectionError] = []
    var deviceState: HostDisplayPowerState = .awake
    var applyBeforeFailure = false
    var holdAttempt: Int?
    var holdFirst = false
    var resumeSend: CheckedContinuation<Void, Never>?
    var concurrent = 0
    var maximumConcurrent = 0

    func send(_ state: HostDisplayPowerState, generation: EndpointBindingGeneration) async throws {
        deliveries.append(Delivery(state: state, generation: generation))
        concurrent += 1
        maximumConcurrent = max(maximumConcurrent, concurrent)
        defer { concurrent -= 1 }
        if applyBeforeFailure { deviceState = state }
        if (holdFirst && deliveries.count == 1) || holdAttempt == deliveries.count {
            await withCheckedContinuation { resumeSend = $0 }
        }
        if !failures.isEmpty { throw failures.removeFirst() }
        if let error { throw error }
        deviceState = state
    }
}
