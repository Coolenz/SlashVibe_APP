import Foundation

/// Authentication domain errors. The business side recognizes only these cases and is unaware of UserDefaults/Keychain/HTTP details.
public enum AuthTokenError: LocalizedError, Sendable, Equatable {
    /// No local token (not signed in or the session has been cleared).
    case notAuthenticated
    /// The session is invalid (refresh token invalid / rejected / expired); a new sign-in is required.
    /// `code` keeps the server business code or a local fallback code (such as `MISSING_REFRESH_TOKEN`).
    case sessionInvalidated(code: String)
    /// Refresh failed but session invalidity cannot yet be determined (network, 5xx, abnormal response, etc.).
    case refreshFailed

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            return "No authentication token is available."
        case .sessionInvalidated(let code):
            return "The auth session was invalidated: [\(code)]"
        case .refreshFailed:
            return "The auth token could not be refreshed."
        }
    }
}

/// Access token source (JWT Bearer). The client treats the token as an opaque string and does not parse it.
public protocol AuthTokenSource: Sendable {
    /// Current access token; throws ``AuthTokenError.notAuthenticated`` when not signed in / no token.
    func currentToken() async throws -> String
    /// Force a refresh and return a new token (the caller retries once after a 401).
    func refresh() async throws -> String
    /// Whether local credentials are held (class A pre-check "not signed in" determination, capture-settlement.md "Failure classification"):
    /// the refresh credential is authoritative (access missing but refresh present counts as recoverable by refresh, not as not signed in).
    /// Only probes possession; does not trigger a refresh and does not return token content.
    func hasLocalCredentials() async -> Bool
}
