import Foundation
import SlashVibeDomain

/// Voice activity state the screen projection cares about.
///
/// This is the Device side's "neutral projection state" and does not depend on the host app's `VoiceSessionState`.
/// The Host maps `VoiceSessionState` to this enum in the adapter layer, and the Device does not need to know voice business details.
public enum DisplayVoiceActivity: String, Sendable, Equatable, Codable {
    case idle
    case preparing
    case connecting
    case recording
    case finalizing
    case failed
}
