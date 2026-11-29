import Foundation
import SlashVibeDomain

/// Record only the website host when no product rule matches, never its path,
/// query, fragment, credentials, or page text. The browser bundle ID stays intact.
enum DictationSourceResolver {
    static func resolve(identity: AppIdentity, classification: SceneClassification, applicationName: String?) -> DictationSourceContext? {
        guard !identity.bundleId.isEmpty else { return nil }
        var name = classification.appName ?? identity.displayName
        if let rawURL = identity.url, let url = URL(string: rawURL),
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           let host = url.host, !host.isEmpty,
           classification.appName == nil || classification.appName == applicationName {
            name = host.lowercased()
        }
        return DictationSourceContext(bundleIdentifier: identity.bundleId, appName: name,
                                      scene: classification.scene, matchedBy: classification.matchedBy)
    }
}
