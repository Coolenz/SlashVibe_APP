import Testing
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication

@MainActor
@Suite
struct HostConversationScrollCoordinatorTests {
    private let anchor = JumpAnchor.application(.codexThread(id: "target"))
    private func directive(
        _ direction: USBInputReport.HostScroll, task: UInt64 = 10, snapshot: UInt64 = 20
    ) -> HostScrollDirective {
        HostScrollDirective(
            direction: direction,
            target: direction == .none ? nil : USBInputReport.Target(taskID: task, snapshotNumber: snapshot))
    }
    private func make(_ port: ScrollPortDouble, _ gate: ScrollGateDouble) -> HostConversationScrollCoordinator {
        HostConversationScrollCoordinator(port: port, canScroll: { _ in gate.ready }, log: { _, _ in }, automaticFrames: false)
    }

    @Test
    func scrollingWaitsForTheHandoffAndARequestThatEndedBeforeItIsDropped() {
        let port = ScrollPortDouble(), gate = ScrollGateDouble()
        let coordinator = make(port, gate)
        coordinator.receive(directive(.down), anchor: anchor, now: 0)
        coordinator.tick(now: 0.1)
        #expect(port.preparations == 0)
        coordinator.receive(directive(.none), anchor: nil, now: 0.11)
        gate.ready = true
        coordinator.tick(now: 0.15)
        #expect(port.preparations == 0 && port.pixels.isEmpty)

        // A new scroll after the takeover completes starts as usual.
        coordinator.receive(directive(.down), anchor: anchor, now: 0.2)
        coordinator.tick(now: 0.3)
        coordinator.tick(now: 0.35)
        #expect(port.preparations == 1 && port.pixels.last! > 0)
    }

    @Test
    func aHoldScrollsWithoutFurtherReportsAndReversalDropsTheOldDirection() {
        let port = ScrollPortDouble(), gate = ScrollGateDouble()
        gate.ready = true
        let coordinator = make(port, gate)
        coordinator.receive(directive(.down), anchor: anchor, now: 0)
        coordinator.tick(now: 0)
        coordinator.tick(now: 0.5)
        let afterHalfSecond = port.pixels.count
        // The device no longer reports while held: no renewal, and scrolling does not stop.
        coordinator.tick(now: 2)
        #expect(port.pixels.count > afterHalfSecond && port.pixels.allSatisfy { $0 > 0 })

        coordinator.receive(directive(.up), anchor: anchor, now: 2.1)
        coordinator.tick(now: 2.1)
        coordinator.tick(now: 2.2)
        #expect(port.pixels.last! < 0)

        // After returning to center it decelerates to a stop, and then there is no more displacement.
        coordinator.receive(directive(.none), anchor: nil, now: 2.3)
        for frame in 0..<60 { coordinator.tick(now: 2.3 + Double(frame) * 0.02) }
        let settled = port.pixels.count
        for frame in 0..<20 { coordinator.tick(now: 4 + Double(frame) * 0.02) }
        #expect(port.pixels.count == settled)
    }

    @Test
    func anotherTasksScrollReplacesTheCurrentOneAndNeedsItsOwnHandoff() {
        let port = ScrollPortDouble(), gate = ScrollGateDouble()
        gate.ready = true
        let coordinator = make(port, gate)
        coordinator.receive(directive(.down), anchor: anchor, now: 0)
        coordinator.tick(now: 0)
        let preparations = port.preparations

        // The scroll of a new task has no takeover position: the current one stops, and the new one does not start.
        coordinator.receive(directive(.down, task: 11), anchor: nil, now: 0.1)
        coordinator.tick(now: 0.2)
        coordinator.tick(now: 0.3)
        #expect(port.preparations == preparations)
        let stopped = port.pixels.count
        coordinator.tick(now: 0.5)
        #expect(port.pixels.count == stopped)

        let otherAnchor = JumpAnchor.application(.codexThread(id: "other"))
        coordinator.receive(directive(.down, task: 11), anchor: otherAnchor, now: 0.6)
        coordinator.tick(now: 0.6)
        coordinator.tick(now: 0.7)
        #expect(port.preparations == preparations + 1 && port.pixels.count > stopped)
        // Adopting a newer snapshot for the same task does not count as a new scroll.
        coordinator.receive(directive(.down, task: 11, snapshot: 99), anchor: nil, now: 0.8)
        coordinator.tick(now: 0.8)
        #expect(port.preparations == preparations + 1)
    }

    @Test
    func cancelAndScrollFailureStopUntilTheNextRequest() {
        let port = ScrollPortDouble(), gate = ScrollGateDouble()
        gate.ready = true
        let coordinator = make(port, gate)
        coordinator.receive(directive(.down), anchor: anchor, now: 0)
        coordinator.tick(now: 0)
        coordinator.cancel()
        let cancelled = port.pixels.count
        coordinator.tick(now: 0.2)
        #expect(port.pixels.count == cancelled)

        coordinator.receive(directive(.down), anchor: anchor, now: 0.3)
        coordinator.tick(now: 0.3)
        port.fail = true
        coordinator.tick(now: 0.35)
        port.fail = false
        let failed = port.pixels.count
        coordinator.tick(now: 0.5)
        #expect(port.pixels.count == failed)

        coordinator.receive(directive(.down), anchor: anchor, now: 0.6)
        coordinator.tick(now: 0.6)
        coordinator.tick(now: 0.65)
        #expect(port.pixels.count > failed)

        // No scroll direction, or the scroll has no task target: no preparation, no displacement.
        let idlePort = ScrollPortDouble(), idleGate = ScrollGateDouble()
        idleGate.ready = true
        let idle = make(idlePort, idleGate)
        idle.receive(directive(.none), anchor: anchor, now: 0)
        idle.receive(HostScrollDirective(direction: .up, target: nil), anchor: anchor, now: 0.1)
        idle.tick(now: 0.2)
        #expect(idlePort.preparations == 0 && idlePort.pixels.isEmpty)
    }
}

@MainActor
private final class ScrollGateDouble { var ready = false }
@MainActor
private final class ScrollPortDouble: HostConversationScrollPort {
    var preparations = 0
    var pixels: [Int] = []
    var fail = false
    func prepare(for anchor: JumpAnchor) throws(HostConversationScrollError) { preparations += 1 }
    func scroll(pixels: Int) throws(HostConversationScrollError) {
        if fail { throw .targetChanged }
        self.pixels.append(pixels)
    }
    func clearTarget() {}
}
