import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceRuntimeCore

/// Tracking input state: how key edges, joystick direction, host scroll requirements and input state invalidation are derived from device reports.
@Suite
struct CDCInputStateTests {
    typealias Keys = USBInputReport.Keys
    private typealias Change = ScreenJoystickChange

    /// Build one input state body; `tail` is the raw bytes of the optional segment.
    private static func report(
        kind: UInt8 = 0,
        pageKnown: Bool = true,
        keys: Keys = [],
        direction: UInt8 = 0,
        pressed: Keys = [],
        targeted: Keys = [],
        hasOtherCandidate: Bool = false,
        scroll: UInt8 = 0,
        time: UInt32 = 100,
        tail: Data = Data()
    ) throws -> USBInputReport {
        var body = Data([
            USBDeviceBusinessType.inputState.rawValue,
            kind | (pageKnown ? 4 : 0) | (hasOtherCandidate ? 8 : 0),
            keys.rawValue | (direction << 4),
            pressed.rawValue | (targeted.rawValue << 4),
            scroll,
        ])
        body.append(USBBinaryCodec.uint32(time))
        body.append(contentsOf: tail)
        return try #require(USBInputReport(body: body))
    }

    private static func key(
        _ kind: ScreenPhysicalInputKind, _ sequence: UInt8, at time: UInt32,
        target: USBInputReport.Target? = nil
    ) -> ScreenInboundEvent {
        .physicalInput(ScreenInputEvent(kind: kind, sequence: sequence, sampleMilliseconds: time, target: target))
    }

    private static func joystick(_ direction: ScreenJoystickDirection, at time: UInt32) -> ScreenInboundEvent {
        .joystickDirection(Change(direction: direction, sampleMilliseconds: time))
    }

    private static let practiceTask = USBInputReport.Target(taskID: 42, snapshotNumber: 2)

    private static var targetBytes: Data {
        USBBinaryCodec.uint64(42) + USBBinaryCodec.uint64(2)
    }

    @Test
    func keyEdgesComeFromTheDifferenceBetweenReports() throws {
        var state = CDCInputState()
        #expect(state.consume(try Self.report(kind: 1)).isEmpty)
        let down = state.consume(try Self.report(keys: .key1, pressed: .key1, time: 101))
        #expect(down == [Self.key(.key1Down, 0, at: 101)])

        // No report while held; each newly pressed key in the same state yields one edge, press first and then release.
        let chord = state.consume(try Self.report(keys: [.key1, .key2, .key3], pressed: [.key2, .key3], time: 102))
        #expect(chord == [Self.key(.key2Down, 1, at: 102), Self.key(.key3Down, 2, at: 102)])
        let released = state.consume(try Self.report(time: 103))
        #expect(released == [
            Self.key(.key1Up, 3, at: 103), Self.key(.key2Up, 4, at: 103), Self.key(.key3Up, 5, at: 103),
        ])

        // KEY4 is the host's display source switch key: it only produces a switch request, not a host key edge.
        #expect(state.consume(try Self.report(keys: .key4, pressed: .key4, time: 104))
            == [.sourceSwitchRequested(sampledMilliseconds: 104)])
    }

    @Test
    func aTargetedKey1PressCarriesItsTask() throws {
        var state = CDCInputState()
        #expect(state.consume(try Self.report(kind: 1)).isEmpty)
        let targeted = state.consume(try Self.report(
            keys: .key1, pressed: .key1, targeted: .key1, time: 101, tail: Self.targetBytes))
        #expect(targeted == [Self.key(.key1Down, 0, at: 101, target: Self.practiceTask)])
        // The target belongs only to that one press; while held, other keys without a target behave as usual.
        let next = state.consume(try Self.report(keys: [.key1, .key2], pressed: .key2, time: 102))
        #expect(next == [Self.key(.key2Down, 1, at: 102)])
    }

    @Test
    func aKey1PressWhileTheOtherRowIsFocusedCarriesTheDictationCandidate() throws {
        var state = CDCInputState()
        #expect(state.consume(try Self.report(kind: 1)).isEmpty)
        let candidate = USBInputReport.OtherCandidate(waitingID: 55, optionID: 66, round: 3)
        let tail = Self.targetBytes + USBBinaryCodec.uint64(55) + USBBinaryCodec.uint64(66)
            + USBBinaryCodec.uint32(3)
        let press = state.consume(try Self.report(
            keys: .key1, pressed: .key1, targeted: .key1, hasOtherCandidate: true, time: 101, tail: tail))
        #expect(press == [.physicalInput(ScreenInputEvent(
            kind: .key1Down, sequence: 0, sampleMilliseconds: 101,
            target: Self.practiceTask, otherCandidate: candidate))])
        // Key release is reported as usual, without a candidate.
        #expect(state.consume(try Self.report(time: 102)) == [Self.key(.key1Up, 1, at: 102)])
    }

    @Test
    func joystickAndScrollChangesAreReportedOnlyWhenTheyChange() throws {
        var state = CDCInputState()
        #expect(state.consume(try Self.report(kind: 1)).isEmpty)
        let up = state.consume(try Self.report(direction: 3, scroll: 1, time: 101, tail: Self.targetBytes))
        #expect(up == [
            Self.joystick(.up, at: 101),
            .hostScroll(HostScrollDirective(direction: .up, target: Self.practiceTask)),
        ])

        // Key pressed while the joystick is held: direction and scroll requirement are unchanged, only a key edge.
        let held = state.consume(try Self.report(
            keys: .key2, direction: 3, pressed: .key2, scroll: 1, time: 102, tail: Self.targetBytes))
        #expect(held == [Self.key(.key2Down, 0, at: 102)])

        // Return to center: the scroll requirement ends with it, and no target is carried any more.
        let centered = state.consume(try Self.report(keys: .key2, time: 103))
        #expect(centered == [
            Self.joystick(.center, at: 103),
            .hostScroll(HostScrollDirective(direction: .none, target: nil)),
        ])
        #expect(state.consume(try Self.report(keys: .key2, time: 104)).isEmpty)
    }

    @Test
    func baselineRegistersTheStartingPointAndEndsSustainedInput() throws {
        var state = CDCInputState()
        #expect(state.consume(try Self.report(kind: 1)).isEmpty)
        #expect(state.consume(try Self.report(keys: .key1, pressed: .key1, time: 101)) == [Self.key(.key1Down, 0, at: 101)])

        // The device provides a baseline again: keys held before are no longer valid, and are not treated as user release.
        #expect(state.consume(try Self.report(kind: 1, keys: .key2, time: 102)) == [.inputStateInvalidated])
        // Keys in the baseline were pressed before the baseline, so they produce no press; later releases are as usual.
        #expect(state.consume(try Self.report(time: 103)) == [Self.key(.key2Up, 1, at: 103)])

        // With no key held, the baseline is just a new starting point.
        #expect(state.consume(try Self.report(kind: 1, keys: .key3, time: 104)).isEmpty)
    }

    @Test
    func sourceLostEndsSustainedInputWithoutLookingLikeARelease() throws {
        var state = CDCInputState()
        #expect(state.consume(try Self.report(kind: 1)).isEmpty)
        #expect(state.consume(try Self.report(keys: .key1, pressed: .key1, time: 101)).count == 1)
        #expect(state.consume(try Self.report(kind: 2, time: 102)) == [.inputStateInvalidated])

        // The first change after the source recovers is as usual, with no release re-issued.
        #expect(state.consume(try Self.report(keys: .key2, pressed: .key2, time: 103)) == [Self.key(.key2Down, 1, at: 103)])

        var idle = CDCInputState()
        #expect(idle.consume(try Self.report(kind: 1)).isEmpty)
        #expect(idle.consume(try Self.report(kind: 2, time: 102)).isEmpty)

        // The joystick stays deflected but the page produces no scrolling: the deflection is still held input.
        var deflected = CDCInputState()
        #expect(deflected.consume(try Self.report(kind: 1)).isEmpty)
        #expect(deflected.consume(try Self.report(direction: 2, time: 101)) == [Self.joystick(.right, at: 101)])
        #expect(deflected.consume(try Self.report(kind: 1, time: 102)) == [.inputStateInvalidated])
    }

    @Test
    func theFirstChangeWithoutABaselineTrustsThePressedBits() throws {
        var state = CDCInputState()
        let first = state.consume(try Self.report(keys: [.key1, .key2], pressed: .key2, time: 101))
        // Only a new press flagged by the device counts as a press; direction and scroll requirement are each carried once, so the host matches the current state.
        #expect(first == [
            Self.key(.key2Down, 0, at: 101),
            Self.joystick(.center, at: 101),
            .hostScroll(HostScrollDirective(direction: .none, target: nil)),
        ])
    }
}
