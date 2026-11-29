import Foundation

/// Key input event from host → plugin (Domain shape, plugin-link-v1 "Input event channel").
/// KEY1–3 state edges: both press and release are reported, pairing is decided in the plugin; the device side has already deduplicated by state.
public struct DevicePluginKeyEvent: Equatable, Sendable {
    /// Closed set of key numbers (device physical keys KEY1–3).
    public enum Key: UInt8, Equatable, Sendable {
        case key1 = 1
        case key2 = 2
        case key3 = 3
    }

    public let key: Key
    /// true = pressed, false = released.
    public let pressed: Bool
    /// Monotonically increasing event number within a device session, resent with the same number; anchor for ordering and deduplication.
    public let sequence: UInt32
    /// Device sampling time (low 32 bits of a monotonic clock, 0 is valid).
    public let eventTimeMilliseconds: UInt32
    /// Device input generation; a jump voids the previous state.
    public let generation: UInt32

    public init(
        key: Key,
        pressed: Bool,
        sequence: UInt32,
        eventTimeMilliseconds: UInt32,
        generation: UInt32
    ) {
        self.key = key
        self.pressed = pressed
        self.sequence = sequence
        self.eventTimeMilliseconds = eventTimeMilliseconds
        self.generation = generation
    }
}
