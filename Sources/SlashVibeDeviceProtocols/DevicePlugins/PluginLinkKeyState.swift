import Foundation
import SlashVibeDomain

/// Wire payload of keyState (plugin-link-v1 "Input event channel"): KEY1–3 state edges,
/// both press and release go downstream, and the plugin does not ACK. Events go downstream only during an active display session.
public struct PluginLinkKeyState: Equatable, Sendable, Codable {
    /// Key number, 1–3.
    public let key: Int
    /// true = pressed, false = released.
    public let pressed: Bool
    /// Monotonically increasing event number within the device session.
    public let sequence: Int
    /// Device sampling time (low 32 bits of the monotonic clock).
    public let eventTimeMs: Int
    /// Device input generation.
    public let generation: Int

    public init(
        key: Int,
        pressed: Bool,
        sequence: Int,
        eventTimeMs: Int,
        generation: Int
    ) {
        self.key = key
        self.pressed = pressed
        self.sequence = sequence
        self.eventTimeMs = eventTimeMs
        self.generation = generation
    }
}
