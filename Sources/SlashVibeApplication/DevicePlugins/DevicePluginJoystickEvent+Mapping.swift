import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

extension DevicePluginJoystickEvent {
    /// Device joystick change during streaming → plugin input event. KEY1–3 key presses are outside the joystick channel's scope,
    /// and nil is returned for the router to drop; for the direction value domain see `DevicePluginDisplayInputEvent.Direction`.
    init?(displayInput: DevicePluginDisplayInputEvent) {
        let fact: Fact
        switch displayInput.kind {
        case .key:
            return nil
        case .joystickDirection:
            guard let direction = DevicePluginDisplayInputEvent.Direction(
                rawValue: displayInput.value)
            else { return nil }
            fact = .direction(direction.semantic)
        case .reset:
            fact = .reset
        }
        self.init(
            fact: fact,
            sequence: displayInput.eventID,
            eventTimeMilliseconds: displayInput.sampledMilliseconds,
            generation: displayInput.inputGeneration)
    }
}
