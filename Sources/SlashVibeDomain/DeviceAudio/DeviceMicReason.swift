import Foundation

/// Business reasons for `micSubscribeDenied` and `micStopped` (the microphone subset of the
/// plugin-link-v1 "termination reason catalog"); the rawValue is the wire string.
public enum DeviceMicReason: String, Sendable, Codable, CaseIterable {
    /// Device not connected, or audio capability unavailable.
    case deviceUnavailable
    /// The Mac has no default input device, or capture on the default input failed to start or ended midway.
    case inputUnavailable
    /// The host has no microphone authorization.
    case permissionDenied
    /// Capture was interrupted by a macOS audio configuration change; resubscribing recovers it.
    case interrupted
}
