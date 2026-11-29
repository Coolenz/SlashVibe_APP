import Foundation

/// One scene classification result (local classification, used for upload payload assembly + diagnostics/logging).
public struct SceneClassification: Sendable, Equatable {
    public let scene: Scene
    public let matchedBy: SceneMatchOrigin
    /// The specific rule string that matched (for debugging; nil for the fallback).
    public let matchedPattern: String?
    /// Name after product normalization (non-nil when recognizedApps matched).
    public let appName: String?

    public init(
        scene: Scene,
        matchedBy: SceneMatchOrigin,
        matchedPattern: String? = nil,
        appName: String? = nil
    ) {
        self.scene = scene
        self.matchedBy = matchedBy
        self.matchedPattern = matchedPattern
        self.appName = appName
    }
}
