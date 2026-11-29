import Foundation

public enum HardwareSourceKind: String, Sendable, Equatable {
    case onScreenButton
    case globalSpaceKey
    case globalShortcut
    case globalRightCommandKey
    case keyboardRotaryTest
    /// Physical keys and joystick the screen reports over USB.
    case screen
}

public enum HardwareEventKind: String, Sendable, Equatable {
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

public struct HardwareEvent: Sendable, Equatable {
    public let source: HardwareSourceKind
    public let kind: HardwareEventKind
    public let occurredAt: Date

    public init(
        source: HardwareSourceKind,
        kind: HardwareEventKind,
        occurredAt: Date = Date()
    ) {
        self.source = source
        self.kind = kind
        self.occurredAt = occurredAt
    }
}

public enum HardwareIntent: Sendable, Equatable {
    case none
    case startVoiceCapture(source: HardwareSourceKind)
    case stopVoiceCapture(source: HardwareSourceKind)
    case confirmVoiceInput(source: HardwareSourceKind)
    case cancelVoiceInput(source: HardwareSourceKind)
    case switchWindow(direction: WindowSwitchDirection, source: HardwareSourceKind)
    case pressReturnKey(source: HardwareSourceKind)
}

public protocol HardwareEventSource: Sendable {
    var events: AsyncStream<HardwareEvent> { get }
}
