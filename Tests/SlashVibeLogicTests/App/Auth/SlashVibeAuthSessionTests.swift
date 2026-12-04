import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

private final class RefreshCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }

    func snapshot() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private func makeMockAuthClient(counter: RefreshCallCounter) -> SlashVibeAuthClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [AuthSessionMockURLProtocol.self]
    AuthSessionMockURLProtocol.refreshCounter = counter

    return SlashVibeAuthClient(
        authBaseURL: URL(string: TestFixtures.authBaseURL)!,
        userBaseURL: URL(string: TestFixtures.userBaseURL)!,
        session: URLSession(configuration: configuration),
        recipientPolicy: TestFixtures.recipientPolicy
    )
}

private final class AuthSessionMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var refreshCounter: RefreshCallCounter?
    nonisolated(unsafe) static var responseMode: AuthSessionMockResponseMode = .success

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let path = request.url?.path ?? ""

        switch Self.responseMode {
        case .profileOnly:
            handleProfileOnly(path: path)
        case .success, .refreshInvalid, .serverError, .networkFailure:
            handleRefresh(path: path)
        }
    }

    private func handleProfileOnly(path: String) {
        guard path == "/v1/user/me" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        respond(
            statusCode: 200,
            body: """
            {"user":{"id":"sub-1","email":"admin@test.dev","displayName":"Alex","createdAt":1700000000}}
            """
        )
    }

    private func handleRefresh(path: String) {
        guard path == "/v1/auth/refresh" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        Self.refreshCounter?.increment()

        switch Self.responseMode {
        case .success:
            respond(
                statusCode: 200,
                body: """
                {"access_token":"access-refreshed","token_type":"Bearer","expires_in":3600}
                """
            )
        case .refreshInvalid:
            respond(
                statusCode: 401,
                body: """
                {"code":"AUTH_REFRESH_INVALID","message":"invalid or expired refresh token"}
                """
            )
        case .serverError:
            respond(
                statusCode: 500,
                body: """
                {"code":"INTERNAL","message":"internal error"}
                """
            )
        case .networkFailure:
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case .profileOnly:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
        }
    }

    private func respond(statusCode: Int, body: String) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private enum AuthSessionMockResponseMode {
    case success
    case refreshInvalid
    case serverError
    case networkFailure
    case profileOnly
}

private final class SessionInvalidationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }

    func snapshot() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

@Suite("SlashVibeAuthSession", .serialized)
struct SlashVibeAuthSessionTests {

    @Test
    func concurrentRefreshHitsRefreshAPIOnce() async throws {
        AuthSessionMockURLProtocol.responseMode = .success
        let counter = RefreshCallCounter()
        let ephemeral = makeEphemeralDefaults("SlashVibeAuthSessionTests")
        defer { ephemeral.cleanup() }

        let accessProvider = LocalCredentialStore(account: "access-\(UUID().uuidString)", defaults: ephemeral.defaults)
        let refreshProvider = LocalCredentialStore(account: "refresh-\(UUID().uuidString)", defaults: ephemeral.defaults)
        accessProvider.save("access-stale")
        refreshProvider.save("refresh-token")

        let session = SlashVibeAuthSession(
            accessTokenProvider: accessProvider,
            refreshTokenProvider: refreshProvider,
            makeAuthClient: { makeMockAuthClient(counter: counter) }
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    _ = try await session.refresh()
                }
            }
            try await group.waitForAll()
        }

        #expect(counter.snapshot() == 1)
        #expect(try accessProvider.load() == "access-refreshed")
    }

    @Test
    func refreshInvalidClearsSessionAndNotifies() async throws {
        AuthSessionMockURLProtocol.responseMode = .refreshInvalid
        let counter = RefreshCallCounter()
        let invalidations = SessionInvalidationCounter()
        let ephemeral = makeEphemeralDefaults("SlashVibeAuthSessionTests")
        defer { ephemeral.cleanup() }

        let accessProvider = LocalCredentialStore(account: "access-\(UUID().uuidString)", defaults: ephemeral.defaults)
        let refreshProvider = LocalCredentialStore(account: "refresh-\(UUID().uuidString)", defaults: ephemeral.defaults)
        accessProvider.save("access-stale")
        refreshProvider.save("refresh-token")

        let session = SlashVibeAuthSession(
            accessTokenProvider: accessProvider,
            refreshTokenProvider: refreshProvider,
            makeAuthClient: { makeMockAuthClient(counter: counter) },
            onSessionInvalidated: { invalidations.increment() }
        )

        do {
            _ = try await session.refresh()
            Issue.record("Expected refresh to throw")
        } catch let error as AuthTokenError {
            guard case .sessionInvalidated(let code) = error else {
                Issue.record("Expected sessionInvalidated, got \(error)")
                return
            }
            #expect(code == "AUTH_REFRESH_INVALID")
        }

        #expect(!accessProvider.isAvailable)
        #expect(!refreshProvider.isAvailable)
        #expect(invalidations.snapshot() == 1)
    }

    enum NonInvalidatingRefreshError: CaseIterable, Sendable {
        case serverError
        case networkFailure
    }

    /// A non-auth refresh failure (5xx / no network) keeps the local session and triggers no invalidation notification.
    @Test(arguments: NonInvalidatingRefreshError.allCases)
    func nonInvalidatingRefreshErrorKeepsSession(_ mode: NonInvalidatingRefreshError) async throws {
        AuthSessionMockURLProtocol.responseMode = mode == .serverError ? .serverError : .networkFailure
        let counter = RefreshCallCounter()
        let invalidations = SessionInvalidationCounter()
        let ephemeral = makeEphemeralDefaults("SlashVibeAuthSessionTests")
        defer { ephemeral.cleanup() }

        let accessProvider = LocalCredentialStore(account: "access-\(UUID().uuidString)", defaults: ephemeral.defaults)
        let refreshProvider = LocalCredentialStore(account: "refresh-\(UUID().uuidString)", defaults: ephemeral.defaults)
        accessProvider.save("access-stale")
        refreshProvider.save("refresh-token")

        let session = SlashVibeAuthSession(
            accessTokenProvider: accessProvider,
            refreshTokenProvider: refreshProvider,
            makeAuthClient: { makeMockAuthClient(counter: counter) },
            onSessionInvalidated: { invalidations.increment() }
        )

        switch mode {
        case .serverError:
            do {
                _ = try await session.refresh()
                Issue.record("Expected refresh to throw")
            } catch let error as AuthTokenError {
                guard case .refreshFailed = error else {
                    Issue.record("Expected refreshFailed, got \(error)")
                    return
                }
            }
        case .networkFailure:
            do {
                _ = try await session.refresh()
                Issue.record("Expected refresh to throw")
            } catch {
                #expect(error is URLError)
            }
        }

        #expect(try accessProvider.load() == "access-stale")
        #expect(try refreshProvider.load() == "refresh-token")
        #expect(invalidations.snapshot() == 0)
    }

    @Test
    func syncProfileUpdatesCachedDisplayName() async throws {
        AuthSessionMockURLProtocol.responseMode = .profileOnly
        let counter = RefreshCallCounter()
        let ephemeral = makeEphemeralDefaults("SlashVibeAuthSessionTests")
        defer { ephemeral.cleanup() }

        let accessProvider = LocalCredentialStore(account: "access-\(UUID().uuidString)", defaults: ephemeral.defaults)
        let refreshProvider = LocalCredentialStore(account: "refresh-\(UUID().uuidString)", defaults: ephemeral.defaults)
        accessProvider.save("access-token")
        refreshProvider.save("refresh-token")

        let session = SlashVibeAuthSession(
            accessTokenProvider: accessProvider,
            refreshTokenProvider: refreshProvider,
            makeAuthClient: { makeMockAuthClient(counter: counter) }
        )

        await session.syncProfile()

        #expect(session.displayUsername == "admin@test.dev")
        #expect(session.displayName == "Alex")
    }

    @Test
    func clearLocalSessionRemovesCachedProfile() async throws {
        let ephemeral = makeEphemeralDefaults("SlashVibeAuthSessionTests")
        defer { ephemeral.cleanup() }
        ephemeral.defaults.set("admin@test.dev", forKey: InfrastructureStorageKeys.AuthProfile.username)
        ephemeral.defaults.set("Alex", forKey: InfrastructureStorageKeys.AuthProfile.displayName)

        let accessProvider = LocalCredentialStore(account: "access-\(UUID().uuidString)", defaults: ephemeral.defaults)
        let refreshProvider = LocalCredentialStore(account: "refresh-\(UUID().uuidString)", defaults: ephemeral.defaults)
        accessProvider.save("access-token")
        refreshProvider.save("refresh-token")

        let session = SlashVibeAuthSession(
            accessTokenProvider: accessProvider,
            refreshTokenProvider: refreshProvider,
            makeAuthClient: { makeMockAuthClient(counter: RefreshCallCounter()) }
        )

        await session.clearLocalSession()

        #expect(ephemeral.defaults.string(forKey: InfrastructureStorageKeys.AuthProfile.username) == nil)
        #expect(ephemeral.defaults.string(forKey: InfrastructureStorageKeys.AuthProfile.displayName) == nil)
    }
}
