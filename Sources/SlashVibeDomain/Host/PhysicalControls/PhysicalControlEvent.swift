import Foundation

/// Where a physical-control action came from.
public enum PhysicalControlSourceKind: String, Sendable, Equatable {
    case onScreenButton
    case globalSpaceKey
    case globalShortcut
    case globalRightCommandKey
    case keyboardRotaryTest
    /// Physical keys and joystick the screen reports over USB.
    case screen
}

/// What the physical control did.
public enum PhysicalControlEventKind: String, Sendable, Equatable {
    case pushToTalkPressed
    case pushToTalkReleased
    case rotaryClockwise
    case rotaryCounterClockwise
    case pressPrimary
    case pressSecondary
    case dismissSelected
    case switchBoardNext
    case switchBoardPrevious
}

/// One press or turn on a physical control: a device key, joystick or rotary, a Mac global shortcut,
/// or the on-screen button that stands in for the device keys.
///
/// Routing code consumes this type without caring which control produced it; `source` records where
/// the action came from, so `.screen` still identifies input that arrived over the USB link.
public struct PhysicalControlEvent: Sendable, Equatable {
    public let source: PhysicalControlSourceKind
    public let kind: PhysicalControlEventKind
    public let occurredAt: Date

    public init(
        source: PhysicalControlSourceKind,
        kind: PhysicalControlEventKind,
        occurredAt: Date = Date()
    ) {
        self.source = source
        self.kind = kind
        self.occurredAt = occurredAt
    }
}

/// A stream of physical-control actions from every control surface.
public protocol PhysicalControlEventSource: Sendable {
    var events: AsyncStream<PhysicalControlEvent> { get }
}
