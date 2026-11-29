import Foundation

/// A pair of session tokens issued by the backend, which the client stores as opaque strings.
public struct AuthTokenPair: Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String

    public init(accessToken: String, refreshToken: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }
}

/// Input for exchanging an authorization code for tokens (OAuth 2.0 authorization code + PKCE, RFC 7636).
/// `redirectURI` must match exactly the one used when opening the authorization page; the backend validates against it.
public struct AuthorizationCodeGrant: Equatable, Sendable {
    public let code: String
    public let codeVerifier: String
    public let redirectURI: URL
    public let clientID: String

    public init(code: String, codeVerifier: String, redirectURI: URL, clientID: String) {
        self.code = code
        self.codeVerifier = codeVerifier
        self.redirectURI = redirectURI
        self.clientID = clientID
    }
}

/// Token exchange failure. For the interface contract see docs/modules/Auth/browser-sign-in.md "Token exchange".
public enum AuthorizationCodeExchangeError: Error, Equatable, Sendable {
    /// The authorization code is invalid, expired, already used, or the code_verifier does not match: the only option is to sign in again.
    case invalidGrant
    /// The backend returned another business code.
    case rejected(code: String)
    /// The network is unreachable or timed out.
    case transport
    /// The response is not in the agreed shape.
    case invalidResponse
    /// The token exchange address is not on the official backend allowlist, and the request was not sent.
    case recipientNotAllowed(host: String)
}

/// Port for exchanging an authorization code for tokens. The implementation only does the exchange and does not store tokens.
public protocol AuthorizationCodeExchangePort: Sendable {
    /// On failure throws ``AuthorizationCodeExchangeError``.
    func exchange(_ grant: AuthorizationCodeGrant) async throws -> AuthTokenPair
}

/// Failure reasons for one browser sign-in attempt.
public enum BrowserSignInError: Error, Equatable, Sendable {
    /// A sign-in is already waiting for the browser callback.
    case alreadyInProgress
    /// The local callback port is occupied by another program.
    case callbackPortInUse(port: UInt16)
    /// The local callback listener could not start (a system error other than port occupation).
    case callbackListenerFailed(reason: String)
    /// Timed out waiting for the browser callback; this attempt's state is invalidated with it.
    case timedOut
    /// The user canceled.
    case cancelled
    /// The state carried by the callback was not issued by this attempt (forged, expired, or already used) and has been discarded.
    case stateMismatch
    /// The authorization page returned `error` (for example the user denied authorization).
    case authorizationDenied(reason: String)
    /// The callback carries no authorization code.
    case missingAuthorizationCode
    case exchangeFailed(AuthorizationCodeExchangeError)

    /// OAuth error codes in the authorization page callback that mean "the user denied or canceled" (RFC 6749 §4.1.2.1).
    public static let userDeclinedCode = "access_denied"

    /// The user abandoned this attempt themselves: canceled in the app, or denied authorization in the browser. Not counted as a failure.
    public var isUserDeclined: Bool {
        switch self {
        case .cancelled: true
        case .authorizationDenied(let reason): reason == Self.userDeclinedCode
        default: false
        }
    }
}

/// The authorization page of one sign-in. When `didOpen` is false the system could not open the default browser; the sign-in is still waiting for the callback,
/// and putting `url` into any browser can still complete this sign-in.
public struct BrowserAuthorizationPage: Equatable, Sendable {
    public let url: URL
    public let didOpen: Bool

    public init(url: URL, didOpen: Bool) {
        self.url = url
        self.didOpen = didOpen
    }
}

/// Browser sign-in port. Only one at a time; cancellation is done by canceling the task that called `signIn`.
public protocol BrowserSignInPort: Sendable {
    /// Runs one sign-in to completion; on success the tokens have been written to the credential store; on failure throws ``BrowserSignInError``.
    /// After the authorization page address is generated and an open is attempted, `onAuthorizationPage` is called back once, and only then does it start waiting for the callback.
    func signIn(onAuthorizationPage: @escaping @Sendable (BrowserAuthorizationPage) async -> Void) async throws
    /// Open again the authorization page of the sign-in currently in progress (the same state and PKCE).
    /// Returns false when no sign-in is in progress or the system could not open the browser.
    func reopenAuthorizationPage() async -> Bool
}
