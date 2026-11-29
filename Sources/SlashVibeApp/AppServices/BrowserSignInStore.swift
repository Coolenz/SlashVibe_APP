import AppKit
import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure

@MainActor
final class BrowserSignInStore: ObservableObject {
    private let authSession: SlashVibeAuthSession
    private let signInFlow: any BrowserSignInPort
    private let openMainWindow: () -> Void
    private let copyToPasteboard: (String) -> Void
    /// Triggered after sign-in succeeds or when a session already exists at launch (for example, fetching remote scene rules).
    private let onAuthenticated: (@Sendable () async -> Void)?
    /// The most recently started sign-in task. It stays after cancellation: the next sign-in waits for it to finish and for the callback port to free up before starting.
    private var signInTask: Task<Void, Never>?
    /// Sequence number of the current sign-in. After cancellation or a restart the number advances, and results with an old number are no longer written into the snapshot.
    private var signInAttempt = 0
    /// Authorization page address of the current sign-in; the user can copy it when the browser cannot be opened.
    private var signInLink: URL?
    private var wantsAccountMenu = false
    /// The single source of state for the sign-in process. One operation assigns it as a whole once, so the UI receives only one update.
    @Published private(set) var signIn = BrowserSignInSnapshot()

    init(
        authSession: SlashVibeAuthSession,
        signInFlow: any BrowserSignInPort,
        openMainWindow: @escaping () -> Void = {},
        copyToPasteboard: @escaping (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        },
        refreshOnInitialization: Bool = true,
        onAuthenticated: (@Sendable () async -> Void)? = nil
    ) {
        self.authSession = authSession
        self.signInFlow = signInFlow
        self.openMainWindow = openMainWindow
        self.copyToPasteboard = copyToPasteboard
        self.onAuthenticated = onAuthenticated
        Task { [weak self] in
            await authSession.setOnSessionInvalidated {
                Task { @MainActor in self?.sessionDidExpire() }
            }
            guard refreshOnInitialization else { return }
            await self?.syncAccountProfile()
            await self?.refreshAuthenticatedResourcesIfLoggedIn()
        }
    }

    /// Pull `displayName` / email from backend when a session already exists.
    func syncAccountProfile() async {
        guard isLoggedIn else { return }
        await authSession.syncProfile()
        objectWillChange.send()
    }

    var isLoggedIn: Bool {
        authSession.isLoggedIn
    }

    /// Whether software updates can be checked: the open-source build (`build_app.sh --oss`) does not check; the official build's update manifest endpoint requires sign-in.
    /// The launch gate and Settings › About read the same rule.
    var canCheckForUpdates: Bool {
        BackendEndpointConfiguration.softwareUpdateEnabled && isLoggedIn
    }

    // MARK: - Browser sign-in

    /// Sign in with the default browser: a fresh state and PKCE each time. Does not start another when one is already in progress.
    func beginBrowserSignIn() {
        guard !signIn.status.isInProgress else { return }
        let previous = signInTask
        signInAttempt += 1
        let attempt = signInAttempt
        signInLink = nil
        signIn.status = .waitingForBrowser
        signInTask = Task { [weak self, signInFlow] in
            await previous?.value
            var failure: BrowserSignInError?
            do {
                try await signInFlow.signIn { [weak self] page in
                    await self?.authorizationPageDidOpen(page, attempt: attempt)
                }
            } catch let error as BrowserSignInError {
                failure = error
            } catch {
                failure = .callbackListenerFailed(reason: String(describing: error))
            }
            await self?.finishBrowserSignIn(attempt: attempt, error: failure)
        }
    }

    /// Open the same sign-in link again without regenerating state and PKCE.
    func reopenBrowserSignIn() {
        guard signIn.status.isInProgress else { return }
        let attempt = signInAttempt
        Task { [weak self, signInFlow] in
            let didOpen = await signInFlow.reopenAuthorizationPage()
            self?.browserDidOpen(didOpen, attempt: attempt)
        }
    }

    /// Abandon the sign-in in progress: the callback listener closes along with the task cancellation, and late callbacks are no longer accepted.
    func cancelBrowserSignIn() {
        guard signIn.status.isInProgress else { return }
        signInAttempt += 1
        signInTask?.cancel()
        signInLink = nil
        signIn.status = .idle
    }

    /// Put the current sign-in link on the clipboard; does nothing when no sign-in is in progress.
    func copySignInLink() {
        guard let signInLink else { return }
        copyToPasteboard(signInLink.absoluteString)
    }

    /// Dismiss the failure result and return to the signed-out appearance.
    func dismissSignInFailure() {
        guard case .failed = signIn.status else { return }
        signIn.status = .idle
    }

    /// Take the request to "expand the avatar menu for the user" (sign-in has a result); cleared once taken.
    func takeAccountMenuRequest() -> Bool {
        defer { wantsAccountMenu = false }
        return wantsAccountMenu
    }

    private func authorizationPageDidOpen(_ page: BrowserAuthorizationPage, attempt: Int) {
        guard attempt == signInAttempt else { return }
        signInLink = page.url
        browserDidOpen(page.didOpen, attempt: attempt)
    }

    private func browserDidOpen(_ didOpen: Bool, attempt: Int) {
        guard attempt == signInAttempt, signIn.status.isInProgress else { return }
        let status: BrowserSignInStatus = didOpen ? .waitingForBrowser : .browserUnavailable
        guard status != signIn.status else { return }
        signIn.status = status
    }

    private func finishBrowserSignIn(attempt: Int, error: BrowserSignInError?) async {
        let isCurrent = attempt == signInAttempt
        if isCurrent { signInTask = nil }
        // The cancelled attempt: failures no longer surface; if the token was still obtained, the sign-in state has changed, so it settles as usual.
        guard isCurrent || error == nil else { return }
        if !isCurrent {
            signInAttempt += 1
            signInTask?.cancel()
        }
        signInLink = nil
        // Browser redirect back or timeout: the result must be brought to the user. Cancelling in the app by the user themselves is not interrupted.
        // The menu request is written before the snapshot: the UI can pick it up when it receives this update.
        let surfacesResult = isCurrent && error != .cancelled
        if surfacesResult { wantsAccountMenu = true }
        var next = signIn
        next.status = error.flatMap(BrowserSignInFailure.init).map(BrowserSignInStatus.failed) ?? .idle
        if isLoggedIn { next.sessionExpired = false }
        signIn = next
        if surfacesResult { openMainWindow() }
        await refreshAuthenticatedResourcesIfLoggedIn()
    }

    private func sessionDidExpire() {
        signIn.sessionExpired = true
    }

    func logout() async throws {
        try await authSession.logout()
        objectWillChange.send()
    }

    /// Backend nickname; nil when signed out or the profile cache is missing. The display text (including fallback) is decided by the caller.
    var displayName: String? {
        guard isLoggedIn else { return nil }
        return authSession.displayName
    }

    /// Sign-in email (account identifier); nil when signed out or the cache is missing.
    var accountEmail: String? {
        guard isLoggedIn else { return nil }
        return authSession.displayUsername
    }

    /// Account display name: nickname first, falling back to email when missing; nil when signed out.
    var accountDisplayName: String? {
        guard isLoggedIn else { return nil }
        return authSession.accountDisplayName
    }

    /// When signed in, fetch the authenticated remote resource once (scene rules). The caller degrades on failure; it does not throw into the sign-in path.
    private func refreshAuthenticatedResourcesIfLoggedIn() async {
        guard isLoggedIn, let onAuthenticated else { return }
        await onAuthenticated()
    }
}
