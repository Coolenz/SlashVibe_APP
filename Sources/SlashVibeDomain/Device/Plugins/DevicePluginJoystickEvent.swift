import Foundation

/// Joystick input event from host → plugin (Domain shape, plugin-link-v1 "Input event channel").
/// One event carries exactly one change fact (direction change including return to center / generation reset), and the device side
/// has already deduplicated by state; the coordinator only sees this shape, and the wire mapping lives at the Infrastructure boundary
/// (same division of labor as DevicePluginDisplayNotice).
public struct DevicePluginJoystickEvent: Equatable, Sendable {
    /// Closed set of directions; rawValue is the wire string (plugin-link-v1 "Message catalog").
    public enum Direction: String, Equatable, Sendable, Codable {
        case center
        case left
        case right
        case up
        case down
    }

    public enum Fact: Equatable, Sendable {
        /// Direction change; center = return to center. The V6 joystick has direction only, no press source.
        case direction(Direction)
        /// Input generation reset: all input state delivered before this is void.
        case reset
    }

    public let fact: Fact
    /// Monotonically increasing event number within a device session, resent with the same number; anchor for ordering and deduplication.
    public let sequence: UInt32
    /// Device sampling time (low 32 bits of a monotonic clock, 0 is valid).
    public let eventTimeMilliseconds: UInt32
    /// Device input generation; a jump voids the previous state.
    public let generation: UInt32

    public init(
        fact: Fact,
        sequence: UInt32,
        eventTimeMilliseconds: UInt32,
        generation: UInt32
    ) {
        self.fact = fact
        self.sequence = sequence
        self.eventTimeMilliseconds = eventTimeMilliseconds
        self.generation = generation
    }
}
