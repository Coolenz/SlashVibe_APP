import Foundation

/// Product normalization entry: Bundle ID / URL → product name (used only for the App identity in prompts, not involved in scene routing).
public struct RecognizedApp: Sendable, Equatable {
    public let appName: String
    public let bundleIds: [String]
    public let url: String?

    public init(appName: String, bundleIds: [String], url: String? = nil) {
        self.appName = appName
        self.bundleIds = bundleIds
        self.url = url
    }
}
