import Foundation

/// Source of a scene match: Bundle ID match / URL match / no match fallback.
/// The fallback is an explicit result (no match, missing bundleId and URL read failure all go here), so degradation is visible.
/// Codable is for persisting DEBUG debug snapshots as JSON (synthesized implementation, no separate on-the-wire form).
public enum SceneMatchOrigin: String, Sendable, Equatable, Codable {
    case bundleId
    case url
    case fallback
}
