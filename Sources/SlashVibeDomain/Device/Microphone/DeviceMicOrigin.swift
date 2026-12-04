import Foundation

/// Source of a microphone subscription (plugin-link-v1 "Audio channel · delivery principles"): the plugin picks one when subscribing,
/// and only one source is subscribed at a time.
public enum DeviceMicOrigin: String, Sendable, Codable, CaseIterable {
    /// The device's microphone: the real device's UAC microphone, or the input device selected for the simulated device; subscribable when the current endpoint has a microphone configured.
    case deviceMic
    /// The Mac's current default input device; follows macOS default input changes.
    case systemMic

    /// Denial and termination reasons when this source is unavailable.
    public var unavailableReason: DeviceMicReason {
        switch self {
        case .deviceMic: return .deviceUnavailable
        case .systemMic: return .inputUnavailable
        }
    }
}
