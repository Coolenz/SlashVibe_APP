import Foundation

/// Input of scene classification: the foreground app identity.
/// An empty `bundleId` string means unknown (Java / legacy apps without a Bundle); an empty string never matches, and only the URL decides.
public struct AppIdentity: Sendable, Equatable {
    public let bundleId: String
    public let url: String?
    public let displayName: String?

    public init(bundleId: String, url: String? = nil, displayName: String? = nil) {
        self.bundleId = bundleId
        self.url = url
        self.displayName = displayName
    }
}
