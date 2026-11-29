import Foundation

/// Scene classification rule provider. The implementation handles remote fetch + in-memory cache + fallback to the bundled JSON.
/// Callers (classifier / capturer) always get valid rules and are unaware of remote/cache/fallback.
/// Total-function contract: always returns `SceneRules` and never throws (a remote failure falls back to the bundled JSON).
public protocol SceneRulesSource: Sendable {
    func currentRules() async -> SceneRules
}
