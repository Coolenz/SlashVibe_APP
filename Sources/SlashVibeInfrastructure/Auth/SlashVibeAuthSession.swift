import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public enum SlashVibeAuthStorage {
    public static let usernameKey = "slashvibe.auth.username"
    public static let displayNameKey = "slashvibe.auth.displayName"
}

enum JWTPayloadReader {
    static func expirationDate(for token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }

        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 {
            base64.append("=")
        }

        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }

        if let exp = json["exp"] as? TimeInterval {
            return Date(timeIntervalSince1970: exp)
        }
        if let exp = json["exp"] as? Int {
            return Date(timeIntervalSince1970: TimeInterval(exp))
        }
        return nil
    }
}

/// JWT access/refresh dual-token session (`AuthTokenSource`).
/// `currentToken()` refreshes automatically when the token is about to expire (<60s); `refresh()` forces a refresh (the caller retries once after a 401).
/// A refresh failure (`AUTH_REFRESH_INVALID` and other session-invalid codes) → clear the local session and call back `onSessionInvalidated`.
public actor SlashVibeAuthSession: AuthTokenSource {
    private let accessTokenProvider: LocalCredentialStore
    private let refreshTokenProvider: LocalCredentialStore
    nonisolated(unsafe) private let defaults: UserDefaults
    private let makeAuthClient: @Sendable () -> SlashVibeAuthClient
    private var ongoingRefresh: Task<String, Error>?
    private var onSessionInvalidated: (@Sendable () -> Void)?

    public init(
        accessTokenProvider: LocalCredentialStore,
        refreshTokenProvider: LocalCredentialStore,
        makeAuthClient: @escaping @Sendable () -> SlashVibeAuthClient,
        onSessionInvalidated: (@Sendable () -> Void)? = nil
    ) {
        self.accessTokenProvider = accessTokenProvider
        self.refreshTokenProvider = refreshTokenProvider
        // The profile cache (username/displayName) lives in the same domain as the credentials: reuse the
        // defaults instance held by the access provider, injected only once by Composition; UserDefaults is not Sendable, so it is no longer passed
        // across isolation domains as an actor init parameter.
        self.defaults = accessTokenProvider.defaults
        self.makeAuthClient = makeAuthClient
        self.onSessionInvalidated = onSessionInvalidated
    }

    public func setOnSessionInvalidated(_ handler: (@Sendable () -> Void)?) {
        onSessionInvalidated = handler
    }

    public nonisolated var isLoggedIn: Bool {
        accessTokenProvider.isAvailable
    }

    /// Class-A precheck "not signed in" judgment: decided by whether the refresh credential is held -- if access is missing but refresh is present
    /// it is recoverable by refreshing and does not count as not signed in; only when both are missing is it (``AuthTokenSource``).
    public nonisolated func hasLocalCredentials() async -> Bool {
        refreshTokenProvider.isAvailable
    }

    public nonisolated var displayUsername: String? {
        let username = defaults.string(forKey: SlashVibeAuthStorage.usernameKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let username, !username.isEmpty else { return nil }
        return username
    }

    public nonisolated var displayName: String? {
        let name = defaults.string(forKey: SlashVibeAuthStorage.displayNameKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else { return nil }
        return name
    }

    /// Prefer backend `displayName`, then the signed-in account (`displayUsername`).
    public nonisolated var accountDisplayName: String? {
        displayName ?? displayUsername
    }

    /// Writes the token obtained from browser sign-in into the existing credential store; after the profile cache is cleared it is fetched again for the new account.
    public func adopt(_ tokens: AuthTokenPair) async {
        accessTokenProvider.save(tokens.accessToken)
        refreshTokenProvider.save(tokens.refreshToken)
        defaults.removeObject(forKey: SlashVibeAuthStorage.usernameKey)
        defaults.removeObject(forKey: SlashVibeAuthStorage.displayNameKey)
        SlashVibeLog.log("auth browser sign-in adopted tokens", category: .auth)
        await syncProfile()
    }

    /// Refreshes the cached email / displayName (`GET /v1/user/me`).
    /// A no-op when not signed in or on failure, keeping the existing cache.
    public func syncProfile() async {
        guard isLoggedIn else { return }
        do {
            let accessToken = try await currentToken()
            let profile = try await makeAuthClient().fetchCurrentUser(accessToken: accessToken)
            apply(profile: profile)
        } catch {
            SlashVibeLog.log(
                "auth profile sync failed: \(error.localizedDescription)",
                category: .auth,
                level: .debug
            )
        }
    }

    public func logout() async throws {
        clearLocalSession()
    }

    public func clearLocalSession() {
        accessTokenProvider.delete()
        refreshTokenProvider.delete()
        defaults.removeObject(forKey: SlashVibeAuthStorage.usernameKey)
        defaults.removeObject(forKey: SlashVibeAuthStorage.displayNameKey)
    }

    public func currentToken() async throws -> String {
        do {
            try await refreshIfNeeded()
            return try accessTokenProvider.load()
        } catch let error as AuthTokenError {
            throw error
        } catch is LocalCredentialStoreError {
            throw AuthTokenError.notAuthenticated
        } catch let error as SlashVibeAuthError {
            throw Self.domainAuthError(for: error)
        }
    }

    public func refresh() async throws -> String {
        do {
            return try await refreshAccessToken(forced: true)
        } catch let error as AuthTokenError {
            throw error
        } catch is LocalCredentialStoreError {
            throw AuthTokenError.notAuthenticated
        } catch let error as SlashVibeAuthError {
            throw Self.domainAuthError(for: error)
        }
    }

    private func refreshIfNeeded() async throws {
        guard accessTokenProvider.isAvailable else {
            throw AuthTokenError.notAuthenticated
        }

        let token: String
        do {
            token = try accessTokenProvider.load()
        } catch is LocalCredentialStoreError {
            throw AuthTokenError.notAuthenticated
        }

        guard let expiration = JWTPayloadReader.expirationDate(for: token) else {
            return
        }

        let refreshThreshold = Date().addingTimeInterval(60)
        guard expiration <= refreshThreshold else {
            return
        }

        _ = try await refreshAccessToken(forced: false)
    }

    private static func domainAuthError(for error: SlashVibeAuthError) -> AuthTokenError {
        if error.isSessionInvalidating {
            let code: String
            switch error {
            case .missingRefreshToken:
                code = "MISSING_REFRESH_TOKEN"
            case .server(let serverCode, _):
                code = serverCode
            default:
                code = "AUTH_REFRESH_INVALID"
            }
            return .sessionInvalidated(code: code)
        }
        return .refreshFailed
    }

    private func refreshAccessToken(forced: Bool) async throws -> String {
        if let ongoingRefresh {
            return try await ongoingRefresh.value
        }

        let refreshTokenProvider = refreshTokenProvider
        let makeAuthClient = makeAuthClient

        let task = Task<String, Error> {
            guard let refreshToken = try? refreshTokenProvider.load() else {
                throw SlashVibeAuthError.missingRefreshToken
            }
            let newAccessToken = try await makeAuthClient().refresh(refreshToken: refreshToken)
            accessTokenProvider.save(newAccessToken)
            return newAccessToken
        }

        ongoingRefresh = task
        defer { ongoingRefresh = nil }

        do {
            let token = try await task.value
            if forced {
                SlashVibeLog.log("auth token refreshed after 401", category: .auth, level: .warning)
            } else {
                SlashVibeLog.log("auth token proactively refreshed", category: .auth, level: .debug)
            }
            return token
        } catch {
            if forced {
                SlashVibeLog.log(
                    "auth token refresh failed: \(error.localizedDescription)",
                    category: .auth,
                    level: .warning
                )
            } else {
                SlashVibeLog.log(
                    "auth token proactive refresh failed: \(error.localizedDescription)",
                    category: .auth,
                    level: .debug
                )
            }
            try await invalidateSessionIfNeeded(for: error)
            throw error
        }
    }

    private func invalidateSessionIfNeeded(for error: Error) async throws {
        let shouldInvalidate: Bool
        if let authError = error as? SlashVibeAuthError {
            shouldInvalidate = authError.isSessionInvalidating
        } else {
            shouldInvalidate = false
        }
        guard shouldInvalidate else { return }

        clearLocalSession()
        SlashVibeLog.log(
            "auth session invalidated: \(error.localizedDescription)",
            category: .auth,
            level: .error
        )
        onSessionInvalidated?()
    }

    private func apply(profile: SlashVibeUserProfile) {
        defaults.set(profile.email, forKey: SlashVibeAuthStorage.usernameKey)
        defaults.set(profile.displayName, forKey: SlashVibeAuthStorage.displayNameKey)
    }
}
