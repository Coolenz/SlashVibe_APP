import Foundation
import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeDeviceClient

/// Contract test for the delivery rules of the recording state `0x2A`: the turn counter keeps increasing, start and stop are each sent once, and nothing is re-sent after a generation change.
@Suite
@MainActor
struct DeviceRuntimeIPCRecordingStateRelayTests {
    @Test
    func eachRoundSendsOneStartAndOneStopAndRoundsIncrease() async throws {
        let (states, continuation) = AsyncStream.makeStream(
            of: ScreenConnectionState.self, bufferingPolicy: .bufferingNewest(16))
        let recorder = RecordingStateRecorder()
        let relay = DeviceRuntimeIPCRecordingStateRelay(connectionStates: states, send: recorder.send)
        defer { relay.stop(); continuation.finish() }
        relay.start()
        continuation.yield(ready(7))
        await settle()

        relay.recordingStarted()
        relay.recordingStopped()
        relay.recordingStarted()
        relay.recordingStopped()

        // The device only accepts an increasing start and the stop of the same turn; the device only recognizes the turn if the stop arrives after the start.
        try await waitUntil { recorder.deliveries.count == 4 }
        #expect(recorder.deliveries.map(\.state) == [
            USBRecordingState(phase: .started, round: 1),
            USBRecordingState(phase: .stopped, round: 1),
            USBRecordingState(phase: .started, round: 2),
            USBRecordingState(phase: .stopped, round: 2),
        ])
        #expect(Set(recorder.deliveries.map(\.generation)) == [EndpointBindingGeneration(rawValue: 7)])
    }

    @Test
    func nothingIsSentWithoutAReadyDeviceAndReadyDoesNotReplay() async throws {
        let (states, continuation) = AsyncStream.makeStream(
            of: ScreenConnectionState.self, bufferingPolicy: .bufferingNewest(16))
        let recorder = RecordingStateRecorder()
        let relay = DeviceRuntimeIPCRecordingStateRelay(connectionStates: states, send: recorder.send)
        defer { relay.stop(); continuation.finish() }
        relay.start()

        relay.recordingStarted()
        relay.recordingStopped()
        continuation.yield(ready(7))
        await settle()

        // With no ready device there is no one to notify; a device becoming ready later does not get old turns re-sent.
        #expect(recorder.deliveries.isEmpty)
    }

    @Test
    func reconnectDropsTheOpenRoundAndRoundsKeepIncreasing() async throws {
        let (states, continuation) = AsyncStream.makeStream(
            of: ScreenConnectionState.self, bufferingPolicy: .bufferingNewest(16))
        let recorder = RecordingStateRecorder()
        let relay = DeviceRuntimeIPCRecordingStateRelay(connectionStates: states, send: recorder.send)
        defer { relay.stop(); continuation.finish() }
        relay.start()
        continuation.yield(ready(7))
        await settle()

        // A stop with no reported start produces no notification.
        relay.recordingStopped()
        relay.recordingStarted()
        try await waitUntil { recorder.deliveries.count == 1 }

        continuation.yield(.disconnected)
        continuation.yield(ready(8))
        await settle()
        relay.recordingStopped()
        relay.recordingStarted()
        relay.recordingStopped()

        // On a device generation change the turn state is cleared: turns not ended before the change get no stop re-sent, later starts keep increasing, and belong to the new connection generation.
        try await waitUntil { recorder.deliveries.count == 3 }
        #expect(recorder.deliveries.map(\.state) == [
            USBRecordingState(phase: .started, round: 1),
            USBRecordingState(phase: .started, round: 2),
            USBRecordingState(phase: .stopped, round: 2),
        ])
        #expect(recorder.deliveries.map(\.generation.rawValue) == [7, 8, 8])
    }

    private func ready(_ generation: UInt64) -> ScreenConnectionState {
        ScreenConnectionState(phase: .ready,
            bindingGeneration: EndpointBindingGeneration(rawValue: generation))
    }

    /// Connection state reaches the relay through an async stream; yield a few ticks to make sure the relay consumes it before subsequent calls.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !(await condition()), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await condition())
    }
}

@MainActor
private final class RecordingStateRecorder {
    struct Delivery {
        let state: USBRecordingState
        let generation: EndpointBindingGeneration
    }

    var deliveries: [Delivery] = []

    func send(_ state: USBRecordingState, generation: EndpointBindingGeneration) async throws {
        deliveries.append(Delivery(state: state, generation: generation))
    }
}
