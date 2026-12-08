import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

/// Shape guard for the subscription streams of the two CDC control-plane channels (AsyncStream single-consumer semantics):
/// every subscription returns an independent new stream, and cancelling a consumer task terminates only its own subscription — the coordinator
/// re-subscribes on every stop → start round; with a single-stream shape, stop would burn the stream and start would receive 0 items.
@Suite struct CDCChannelSubscriptionTests {

    private func makeBinding(generation: UInt64) -> CDCTransport.SessionBinding {
        CDCTransport.SessionBinding(
            source: ObjectIdentifier(NSObject()),
            sessionID: 1,
            generation: generation
        )
    }

    private func makeInputEvent(sequence: UInt8) -> ScreenInboundEvent {
        .physicalInput(ScreenInputEvent(
            kind: .key1Down,
            sequence: sequence,
            sampleMilliseconds: UInt32(sequence)
        ))
    }

    @Test
    func inboundConsumerCancelTerminatesOnlyItsOwnSubscription() async throws {
        let channel = CDCInboundChannel(historyLimit: 4)
        let binding = makeBinding(generation: 1)

        // Consumer A (shape of the coordinator's start): receives the first item then cancels (shape of stop).
        let collectedA = Collector<ScreenInboundObservation>()
        let consumerA = Task { [channel, collectedA] in
            for await observation in channel.makeEventsStream() {
                collectedA.append(observation)
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        channel.publish(makeInputEvent(sequence: 1), binding: binding)
        try await collectedA.waitForCount(1)
        consumerA.cancel()
        try await Task.sleep(for: .milliseconds(20))

        // Consumer B (shape of the re-login start): after A cancels, still receives later deliveries as usual.
        let collectedB = Collector<ScreenInboundObservation>()
        let consumerB = Task { [channel, collectedB] in
            for await observation in channel.makeEventsStream() {
                collectedB.append(observation)
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        channel.publish(makeInputEvent(sequence: 2), binding: binding)
        try await collectedB.waitForCount(1)
        consumerB.cancel()
        #expect(collectedA.values.count == 1)
        #expect(collectedB.values.count == 1)
    }

    /// Subscription collector (lock-protected array + polling wait).
    final class Collector<Element>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Element] = []

        func append(_ element: Element) {
            lock.lock()
            storage.append(element)
            lock.unlock()
        }

        var values: [Element] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        func waitForCount(
            _ expected: Int,
            timeout: TimeInterval = 2,
            sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            await eventuallyHolds(timeout: .seconds(timeout), sourceLocation: sourceLocation) {
                self.values.count >= expected
            }
        }
    }
}
