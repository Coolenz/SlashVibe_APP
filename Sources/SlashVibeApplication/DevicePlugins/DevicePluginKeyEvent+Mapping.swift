import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

extension DevicePluginKeyEvent {
    /// Device key change during streaming → plugin key event. Only kind = key; joystick facts are outside the key channel's
    /// scope, and nil is returned for the router to drop (value domain see `DevicePluginDisplayInputEvent.Kind.key`).
    init?(displayInput: DevicePluginDisplayInputEvent) {
        guard displayInput.kind == .key,
              let key = Key(rawValue: displayInput.element)
        else { return nil }
        self.init(
            key: key,
            pressed: displayInput.value == 1,
            sequence: displayInput.eventID,
            eventTimeMilliseconds: displayInput.sampledMilliseconds,
            generation: displayInput.inputGeneration)
    }
}
