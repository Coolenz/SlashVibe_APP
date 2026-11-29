import Foundation
import Testing
@testable import SlashVibeDomain
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceProtocols
@testable import SlashVibeDeviceRuntimeCore

@Suite
struct CDCInboundChannelTests {
    typealias Keys = USBInputReport.Keys

    private static func report(keys: Keys, time: UInt32 = 1) -> USBInputReport {
        var body = Data([
            USBDeviceBusinessType.inputState.rawValue, 0,
            keys.rawValue, keys.rawValue, 0,
        ])
        body.append(USBBinaryCodec.uint32(time))
        return USBInputReport(body: body)!
    }

    @Test
    func resetRestartsTheInputStateButKeepsActiveSubscriptions() async {
        // reset clears the device's input state but does not terminate the subscription stream: active subscribers keep receiving later events.
        let channel = CDCInboundChannel(historyLimit: 1)
        let source = NSObject()
        let binding = CDCSessionBinding(source: ObjectIdentifier(source), sessionID: 2, generation: 2)
        var iterator = channel.makeEventsStream().makeAsyncIterator()

        // A key held before the generation change produces no release in the new connection.
        channel.publish(Self.report(keys: .key1, time: 100), binding: binding)
        #expect(await iterator.next()?.event == .physicalInput(ScreenInputEvent(
            kind: .key1Down, sequence: 0, sampleMilliseconds: 100)))
        channel.reset()
        channel.publish(probe(3), binding: binding)
        #expect(await iterator.next()?.event == probe(3))
        channel.publish(Self.report(keys: [], time: 101), binding: binding)
        #expect(await iterator.next()?.event == .joystickDirection(ScreenJoystickChange(
            direction: .center, sampleMilliseconds: 101)))
    }

    @Test
    func maintenanceOverflowRejectsOverflowEventAndAllFollowingEvents() async {
        let reservation = CDCFirmwareMaintenanceReservation(
            id: UUID(), lifecycleEpoch: 1, ownershipEpoch: 1, expectedPath: "/dev/test"
        )
        for index in 0..<256 {
            #expect(reservation.publish(.line("ACK-\(index)")) == .enqueued)
        }
        #expect(reservation.publish(.line("DONE")) == .dropped)
        #expect(reservation.publish(.line("after-overflow")) == .terminated)

        var iterator = reservation.events.makeAsyncIterator()
        for index in 0..<256 {
            #expect(await iterator.next() == .line("ACK-\(index)"))
        }
        #expect(await iterator.next() == nil)

        // A reservation that did not overflow likewise rejects later events after finish.
        let finished = CDCFirmwareMaintenanceReservation(
            id: UUID(), lifecycleEpoch: 1, ownershipEpoch: 1, expectedPath: "/dev/test"
        )
        finished.finish()
        #expect(finished.publish(.line("after-finish")) == .terminated)
    }
}

/// The inbound channel tests care only about publish and subscribe semantics; the event content is replaced by a numbered key edge.
private func probe(_ sequence: UInt8) -> ScreenInboundEvent {
    .physicalInput(ScreenInputEvent(kind: .key1Down, sequence: sequence, sampleMilliseconds: 0))
}
