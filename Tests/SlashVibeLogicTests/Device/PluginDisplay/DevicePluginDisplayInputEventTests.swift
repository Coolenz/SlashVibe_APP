import Foundation
import SlashVibeDeviceProtocols
import Testing

/// Plugin input events are derived from the device's input state reports: KEY1–3 key edges, joystick direction changes, and input invalidation.
/// Event numbers and input generations are assigned by the device runtime and carried through as-is here.
@Suite
struct DevicePluginDisplayInputEventTests {
    /// Key edges and joystick directions are both derived from the device's input state report, with event number and input generation carried as is.
    @Test
    func keyEdgesAndJoystickDirectionsBecomeEvents() throws {
        let keys: [(ScreenPhysicalInputKind, UInt8, UInt8)] = [
            (.key1Down, 1, 1), (.key1Up, 1, 0),
            (.key2Down, 2, 1), (.key2Up, 2, 0),
            (.key3Down, 3, 1), (.key3Up, 3, 0),
        ]
        for (kind, key, value) in keys {
            let event = try #require(DevicePluginDisplayInputEvent(
                inboundEvent: .physicalInput(ScreenInputEvent(kind: kind, sequence: 9, sampleMilliseconds: 77)),
                eventID: 5, inputGeneration: 3))
            #expect(event == DevicePluginDisplayInputEvent(
                kind: .key, eventID: 5, sampledMilliseconds: 77,
                element: key, value: value, inputGeneration: 3))
        }

        let directions: [(ScreenJoystickDirection, DevicePluginDisplayInputEvent.Direction)] = [
            (.center, .center), (.left, .left), (.right, .right), (.up, .up), (.down, .down),
        ]
        for (direction, expected) in directions {
            let event = try #require(DevicePluginDisplayInputEvent(
                inboundEvent: .joystickDirection(ScreenJoystickChange(direction: direction, sampleMilliseconds: 88)),
                eventID: 6, inputGeneration: 3))
            #expect(event == DevicePluginDisplayInputEvent(
                kind: .joystickDirection, eventID: 6, sampledMilliseconds: 88,
                element: 0, value: expected.rawValue, inputGeneration: 3))
        }
    }

    @Test
    func invalidatedInputBecomesAResetAndOtherEventsProduceNothing() throws {
        let reset = try #require(DevicePluginDisplayInputEvent(
            inboundEvent: .inputStateInvalidated, eventID: 8, inputGeneration: 4))

        #expect(reset == DevicePluginDisplayInputEvent(
            kind: .reset, eventID: 8, sampledMilliseconds: 0,
            element: 0, value: 0, inputGeneration: 4))
        #expect(DevicePluginDisplayInputEvent(
            inboundEvent: .hostScroll(HostScrollDirective(direction: .up, target: nil)),
            eventID: 1, inputGeneration: 1) == nil)
        #expect(DevicePluginDisplayInputEvent(
            inboundEvent: .navigationState(DisplayNavigationState(page: .list)),
            eventID: 1, inputGeneration: 1) == nil)
    }
}
