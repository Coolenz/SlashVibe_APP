import Foundation
import SlashVibeInfrastructure

/// Composition owns the network adapter; record views only request optional artwork.
enum WebsiteFavicon {
    private static let loader = WebsiteFaviconLoader()

    static func load(host: String) async -> Data? {
        await loader.load(host: host)
    }
}
