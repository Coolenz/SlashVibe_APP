import Foundation

/// Token recipient allowlist: requests carrying a Bearer, refresh token or authorization code are only sent to hosts approved here.
/// The backend address comes from build configuration and in the open-source build it can be changed to any address; the allowlist blocks sending official tokens to third-party hosts.
public struct TokenRecipientPolicy: Sendable, Equatable {
    /// Exact match or match as a subdomain suffix (`slashvibe.ai` accepts `api.qas.slashvibe.ai`).
    public let allowedDomains: Set<String>
    /// Local loopback addresses (for `build_app.sh --env local` integration testing); plain http is only allowed toward the local machine.
    public let allowsLoopback: Bool

    public init(allowedDomains: Set<String>, allowsLoopback: Bool) {
        self.allowedDomains = Set(allowedDomains.map { $0.lowercased() })
        self.allowsLoopback = allowsLoopback
    }

    /// The official backend. TODO(prod): when switching to the production environment, confirm the production domain is still under `slashvibe.ai`, otherwise add it here.
    public static let official = TokenRecipientPolicy(allowedDomains: ["slashvibe.ai"], allowsLoopback: true)

    public func permits(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased(), !host.isEmpty,
              let scheme = url.scheme?.lowercased() else { return false }
        if Self.loopbackHosts.contains(host) {
            return allowsLoopback && (scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss")
        }
        guard scheme == "https" || scheme == "wss" else { return false }
        return allowedDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static let loopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]
}

/// The request target is not in ``TokenRecipientPolicy``, so the token was not sent.
public struct TokenRecipientNotAllowedError: LocalizedError, Equatable, Sendable {
    public let host: String

    public init(url: URL?) {
        host = url?.host ?? "(none)"
    }

    public var errorDescription: String? {
        "Refused to send SlashVibe credentials to \(host): not an official SlashVibe backend host."
    }
}
