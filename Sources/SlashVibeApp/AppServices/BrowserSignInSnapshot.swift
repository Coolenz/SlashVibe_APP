import SlashVibeDomain

/// The reason the UI explains when sign-in did not complete.
enum BrowserSignInFailure: Equatable {
    /// No result from the browser was received during the wait.
    case timedOut
    /// The callback does not match, the authorization code is invalid, or some other cause that cannot be pinned down: the only option is to sign in once more.
    case incomplete
    case network
    case serviceUnavailable
    case callbackPortInUse(UInt16)

    /// The user cancelling themselves (cancelling in the app, or denying authorization in the browser) is not a failure; returns nil.
    init?(_ error: BrowserSignInError) {
        guard !error.isUserDeclined else { return nil }
        switch error {
        case .timedOut:
            self = .timedOut
        case .callbackPortInUse(let port):
            self = .callbackPortInUse(port)
        case .exchangeFailed(.transport):
            self = .network
        case .exchangeFailed(.rejected), .exchangeFailed(.invalidResponse), .exchangeFailed(.recipientNotAllowed):
            self = .serviceUnavailable
        case .exchangeFailed(.invalidGrant), .stateMismatch, .missingAuthorizationCode,
             .alreadyInProgress, .callbackListenerFailed, .authorizationDenied, .cancelled:
            self = .incomplete
        }
    }
}

/// Progress of browser sign-in.
enum BrowserSignInStatus: Equatable {
    case idle
    /// The authorization page is open in the browser, waiting for the callback and the token exchange.
    case waitingForBrowser
    /// The system could not open the browser. Sign-in is still waiting for the callback: putting the sign-in link into any browser completes it.
    case browserUnavailable
    case failed(BrowserSignInFailure)

    /// This sign-in attempt has no result yet.
    var isInProgress: Bool {
        self == .waitingForBrowser || self == .browserUnavailable
    }
}

/// The combined snapshot of the sign-in process for the UI: the avatar menu, the sidebar account row and the settings page read the same one.
struct BrowserSignInSnapshot: Equatable {
    var status = BrowserSignInStatus.idle
    /// The session was invalidated by the backend and has not been signed in again successfully.
    var sessionExpired = false
}
