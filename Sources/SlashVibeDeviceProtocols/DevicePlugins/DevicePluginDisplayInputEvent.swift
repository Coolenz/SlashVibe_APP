import Foundation
import SlashVibeDomain

/// Changes of the device's keys and joystick during streaming, handed by the device runtime to the holder of the plugin display session.
/// Crosses the wire over the IPC `pluginInputEvents` stream as the JSON encoding of this type.
public struct DevicePluginDisplayInputEvent: Equatable, Sendable, Codable {
    public enum Kind: UInt8, Equatable, Sendable, Codable {
        /// KEY1–3 key state: element is 1...3, value is pressed 1 / released 0.
        case key = 1
        /// Joystick direction change: element is 0, value is the direction (see Direction).
        case joystickDirection = 2
        /// Previous input state is voided: element is 0, value is 0.
        case reset = 4
    }

    public enum Direction: UInt8, Equatable, Sendable, Codable {
        case center = 0
        case up = 1
        case right = 2
        case down = 3
        case left = 4

        /// Semantic direction of plugin-link (Domain closed set).
        public var semantic: DevicePluginJoystickEvent.Direction {
            switch self {
            case .center: return .center
            case .up: return .up
            case .right: return .right
            case .down: return .down
            case .left: return .left
            }
        }
    }

    public var kind: Kind
    /// Monotonically increasing event number within the device runtime; all kinds of events share one counter.
    public var eventID: UInt32
    /// Device sampling time (low 32 bits of the monotonic clock, 0 is valid).
    public var sampledMilliseconds: UInt32
    /// Element number; the value depends on kind (see the Kind comments).
    public var element: UInt8
    /// Value; the value depends on kind (see the Kind comments).
    public var value: UInt8
    /// Input generation: incremented when the input state is voided as a whole.
    public var inputGeneration: UInt32

    public init(
        kind: Kind,
        eventID: UInt32,
        sampledMilliseconds: UInt32,
        element: UInt8,
        value: UInt8,
        inputGeneration: UInt32
    ) {
        self.kind = kind
        self.eventID = eventID
        self.sampledMilliseconds = sampledMilliseconds
        self.element = element
        self.value = value
        self.inputGeneration = inputGeneration
    }

    /// Event interpreted from the device's input state report: key edges of KEY1–3, joystick direction changes, or input state invalidation (turned into a reset).
    /// Other inbound events produce no plugin input and return nil. `eventID` and `inputGeneration` are assigned by the device runtime.
    public init?(
        inboundEvent: ScreenInboundEvent,
        eventID: UInt32,
        inputGeneration: UInt32
    ) {
        let kind: Kind
        let element: UInt8
        let value: UInt8
        let sampledMilliseconds: UInt32
        switch inboundEvent {
        case .physicalInput(let input):
            kind = .key
            element = input.kind.pluginKeyNumber
            value = input.kind.isPressed ? 1 : 0
            sampledMilliseconds = input.sampleMilliseconds
        case .joystickDirection(let change):
            kind = .joystickDirection
            element = 0
            value = Direction(change.direction).rawValue
            sampledMilliseconds = change.sampleMilliseconds
        case .inputStateInvalidated:
            kind = .reset
            element = 0
            value = 0
            sampledMilliseconds = 0
        default:
            return nil
        }
        self.init(
            kind: kind,
            eventID: eventID,
            sampledMilliseconds: sampledMilliseconds,
            element: element,
            value: value,
            inputGeneration: inputGeneration)
    }
}

private extension ScreenPhysicalInputKind {
    /// Key numbers of KEY1–3: key edges received by the host cover only these three keys; KEY4 is used by the device itself.
    var pluginKeyNumber: UInt8 {
        switch self {
        case .key1Down, .key1Up: 1
        case .key2Down, .key2Up: 2
        case .key3Down, .key3Up: 3
        }
    }

    var isPressed: Bool {
        switch self {
        case .key1Down, .key2Down, .key3Down: true
        case .key1Up, .key2Up, .key3Up: false
        }
    }
}

private extension DevicePluginDisplayInputEvent.Direction {
    init(_ direction: ScreenJoystickDirection) {
        switch direction {
        case .center: self = .center
        case .up: self = .up
        case .right: self = .right
        case .down: self = .down
        case .left: self = .left
        }
    }
}
