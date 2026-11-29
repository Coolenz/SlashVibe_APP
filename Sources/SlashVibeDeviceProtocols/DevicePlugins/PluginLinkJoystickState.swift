import Foundation
import SlashVibeDomain

/// Wire payload of joystickState (plugin-link-v1 "Input event channel"). Exactly one fact:
/// direction / reset, either/or, corresponding one to one with the Domain's Fact.
/// Events go downstream only during an active display session, and the plugin does not ACK.
public struct PluginLinkJoystickState: Equatable, Sendable, Codable {
    /// Direction change; center = re-centered. Absent for a non-direction fact.
    public let direction: DevicePluginJoystickEvent.Direction?
    /// Input generation reset: all input state delivered before this is void. Absent for a non-reset fact.
    public let reset: Bool?
    /// Monotonically increasing event number within the device session.
    public let sequence: Int
    /// Device sampling time (low 32 bits of the monotonic clock).
    public let eventTimeMs: Int
    /// Device input generation.
    public let generation: Int

    public init(
        direction: DevicePluginJoystickEvent.Direction?,
        reset: Bool?,
        sequence: Int,
        eventTimeMs: Int,
        generation: Int
    ) {
        self.direction = direction
        self.reset = reset
        self.sequence = sequence
        self.eventTimeMs = eventTimeMs
        self.generation = generation
    }
}
