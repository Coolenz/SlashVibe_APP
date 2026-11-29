import Foundation

/// Deep link that opens a specified bot in Grok Bot (measured on 1.2.3); the same as the exploration build's `grokctl open`.
public enum GrokBotJumpLink {
    public static let bundleIdentifier = "com.anysphere.sand"

    /// botId empty → nil.
    public static func url(botID: String) -> URL? {
        // `queryItems` does not escape & = + in values, which would truncate the id; escape explicitly here.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        guard !botID.isEmpty, let encoded = botID.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var components = URLComponents()
        components.scheme = "grokbot"
        components.host = "app"
        components.path = "/v1/agent"
        components.percentEncodedQuery = "id=\(encoded)"
        return components.url
    }
}
