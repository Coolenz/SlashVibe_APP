import Foundation

/// Source is fixed when recording starts; only the app and a coarse category are persisted, not URLs or on-screen text.
public struct DictationSourceContext: Sendable, Equatable {
    public let bundleIdentifier: String
    public let appName: String?
    public let scene: Scene
    public let matchedBy: SceneMatchOrigin

    public init(bundleIdentifier: String, appName: String?, scene: Scene, matchedBy: SceneMatchOrigin) {
        precondition(!bundleIdentifier.isEmpty, "A dictation source requires an application identity")
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.scene = scene
        self.matchedBy = matchedBy
    }
}
