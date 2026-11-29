import Foundation

/// Address 1 `0x19` input state: when key or joystick state changes, the device reports the complete physical state.
/// A baseline only registers a starting point and source-invalidation cleans up ongoing actions; neither carries new key presses or scrolling.
/// Firmware: `enqueue` in `components/sv_hostlink/src/input/input_report.c`.
public struct USBInputReport: Sendable, Equatable {
    public enum Kind: UInt8, Sendable, Equatable {
        case change = 0
        case baseline = 1
        case sourceLost = 2
    }

    /// Low four bits of the physical state: KEY1 to KEY4.
    public struct Keys: OptionSet, Sendable, Equatable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let key1 = Keys(rawValue: 1 << 0)
        public static let key2 = Keys(rawValue: 1 << 1)
        public static let key3 = Keys(rawValue: 1 << 2)
        public static let key4 = Keys(rawValue: 1 << 3)
    }

    /// Direction in which the device asks the host session to scroll. none after the joystick returns to center or the device cancels scrolling.
    public enum HostScroll: UInt8, Sendable, Equatable, Codable {
        case none = 0
        case up = 1
        case down = 2
    }

    /// The task an input belongs to, and the snapshot number the user saw when making that input.
    public struct Target: Sendable, Equatable, Codable {
        public let taskID: UInt64
        public let snapshotNumber: UInt64

        public init(taskID: UInt64, snapshotNumber: UInt64) {
            self.taskID = taskID
            self.snapshotNumber = snapshotNumber
        }
    }

    /// Dictation candidate supplied by a KEY1 press while focus is on the Other option.
    public struct OtherCandidate: Sendable, Equatable, Codable {
        public let waitingID: UInt64
        public let optionID: UInt64
        public let round: UInt32

        public init(waitingID: UInt64, optionID: UInt64, round: UInt32) {
            self.waitingID = waitingID
            self.optionID = optionID
            self.round = round
        }
    }

    private static let pageKnownFlag: UInt8 = 1 << 2
    private static let otherCandidateFlag: UInt8 = 1 << 3
    private static let reservedFlags: UInt8 = 0xF0

    /// Type, flags, physical state, key changes, host scroll direction and sample time.
    public static let headerLength = 9
    static let targetLength = 16
    static let otherCandidateLength = 20

    public let kind: Kind
    public let pageKnown: Bool
    public let keys: Keys
    public let direction: ScreenJoystickDirection
    /// Keys newly pressed in this report.
    public let pressed: Keys
    /// Among the newly pressed keys, the keys that carry a task target. The device only assigns a target to KEY1.
    public let targeted: Keys
    public let hostScroll: HostScroll
    public let sampleMilliseconds: UInt32
    public let keyTarget: Target?
    public let scrollTarget: Target?
    public let otherCandidate: OtherCandidate?

    /// Parses the body of one input state frame on address 1. Returns nil when the type, length, reserved bits or the correspondence of optional segments do not match.
    public init?(body: Data) {
        let body = Data(body)
        guard body.first == USBDeviceBusinessType.inputState.rawValue,
              body.count >= Self.headerLength,
              let kind = Kind(rawValue: body[1] & 0x03),
              body[1] & Self.reservedFlags == 0,
              let direction = ScreenJoystickDirection(rawValue: body[2] >> 4),
              let hostScroll = HostScroll(rawValue: body[4]),
              let sampleMilliseconds = USBBinaryCodec.readUInt32(body, offset: 5) else { return nil }
        let keys = Keys(rawValue: body[2] & 0x0F)
        let pressed = Keys(rawValue: body[3] & 0x0F)
        let targeted = Keys(rawValue: body[3] >> 4)
        let hasOtherCandidate = body[1] & Self.otherCandidateFlag != 0
        // The key target, scroll target and Other candidate are appended in order, and parsing must consume exactly to the end.
        var expectedLength = Self.headerLength
        var keyTarget: Target?
        if !targeted.isEmpty {
            guard let taskID = USBBinaryCodec.readUInt64(body, offset: expectedLength),
                  let snapshotNumber = USBBinaryCodec.readUInt64(body, offset: expectedLength + 8) else { return nil }
            keyTarget = Target(taskID: taskID, snapshotNumber: snapshotNumber)
            expectedLength += Self.targetLength
        }
        var scrollTarget: Target?
        if hostScroll != .none {
            guard let taskID = USBBinaryCodec.readUInt64(body, offset: expectedLength),
                  let snapshotNumber = USBBinaryCodec.readUInt64(body, offset: expectedLength + 8) else { return nil }
            scrollTarget = Target(taskID: taskID, snapshotNumber: snapshotNumber)
            expectedLength += Self.targetLength
        }
        var otherCandidate: OtherCandidate?
        if hasOtherCandidate {
            // The candidate follows a targeted KEY1 press.
            guard keyTarget != nil,
                  let waitingID = USBBinaryCodec.readUInt64(body, offset: expectedLength),
                  let optionID = USBBinaryCodec.readUInt64(body, offset: expectedLength + 8),
                  let round = USBBinaryCodec.readUInt32(body, offset: expectedLength + 16), round != 0 else { return nil }
            otherCandidate = OtherCandidate(waitingID: waitingID, optionID: optionID, round: round)
            expectedLength += Self.otherCandidateLength
        }
        guard body.count == expectedLength else { return nil }
        switch kind {
        case .change:
            break
        case .baseline, .sourceLost:
            guard pressed.isEmpty, targeted.isEmpty, !hasOtherCandidate else { return nil }
        }
        if kind == .sourceLost {
            // Source invalidation clears the physical state to zero.
            guard keys.isEmpty, direction == .center else { return nil }
        }
        self.kind = kind
        self.pageKnown = body[1] & Self.pageKnownFlag != 0
        self.keys = keys
        self.direction = direction
        self.pressed = pressed
        self.targeted = targeted
        self.hostScroll = hostScroll
        self.sampleMilliseconds = sampleMilliseconds
        self.keyTarget = keyTarget
        self.scrollTarget = scrollTarget
        self.otherCandidate = otherCandidate
    }
}
