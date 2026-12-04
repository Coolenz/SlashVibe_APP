import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeInfrastructure
@testable import SlashVibeApp

@Suite(.serialized)
@MainActor
struct BrowserSignInStorePreviewTests {

    @Test func normalInitializationRefreshesProfileAndAuthenticatedResources() async throws {
        let fixture = try makeFixture(refreshOnInitialization: true)
        defer { fixture.cleanup() }
        let deadline = Date().addingTimeInterval(2)
        while fixture.probe.snapshot.authenticatedCallbacks == 0 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(fixture.probe.snapshot.requests == ["/v1/user/me"])
        #expect(fixture.probe.snapshot.authenticatedCallbacks == 1)
        #expect(fixture.defaults.string(forKey: InfrastructureStorageKeys.AuthProfile.displayName) == "Fixture profile")
        #expect(fixture.service.isLoggedIn)
        #expect(fixture.service.displayName == "Fixture profile")
        #expect(fixture.service.accountEmail == "fixture@example.invalid")
        #expect(fixture.service.accountDisplayName == "Fixture profile")
    }

    private func makeFixture(refreshOnInitialization: Bool) throws -> Fixture {
        let id = UUID().uuidString.lowercased()
        let suite = "BrowserSignInStorePreviewTests.\(id)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let host = "\(id).invalid"
        let probe = CredentialPreviewProbe()
        CredentialPreviewURLProtocol.registry.set(probe, host: host)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CredentialPreviewURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let access = LocalCredentialStore(account: "fixture-access", defaults: defaults)
        let refresh = LocalCredentialStore(account: "fixture-refresh", defaults: defaults)
        access.save("fixture-token-without-expiration")
        defaults.set("Cached preview name", forKey: InfrastructureStorageKeys.AuthProfile.displayName)
        let authURL = try #require(URL(string: "https://\(host)/v1/auth"))
        let userURL = try #require(URL(string: "https://\(host)/v1/user"))
        let authSession = SlashVibeAuthSession(
            accessTokenProvider: access,
            refreshTokenProvider: refresh,
            makeAuthClient: {
                SlashVibeAuthClient(authBaseURL: authURL, userBaseURL: userURL, session: session,
                                    recipientPolicy: TokenRecipientPolicy(allowedDomains: ["invalid"], allowsLoopback: false))
            }
        )
        let signInFlow = BrowserSignInFlow(
            configuration: .official(authOrigin: "https://\(host)"),
            exchanger: SlashVibeAuthClient(authBaseURL: authURL, userBaseURL: userURL, session: session,
                                           recipientPolicy: TokenRecipientPolicy(allowedDomains: ["invalid"], allowsLoopback: false)),
            adoptTokens: { tokens in await authSession.adopt(tokens) },
            openURL: { _ in false })
        let service = BrowserSignInStore(authSession: authSession, signInFlow: signInFlow,
            refreshOnInitialization: refreshOnInitialization,
            onAuthenticated: { probe.recordAuthenticatedCallback() })
        return Fixture(service: service, defaults: defaults, probe: probe, cleanup: {
            session.invalidateAndCancel()
            CredentialPreviewURLProtocol.registry.set(nil, host: host)
            defaults.removePersistentDomain(forName: suite)
        })
    }

    private struct Fixture {
        let service: BrowserSignInStore
        let defaults: UserDefaults
        let probe: CredentialPreviewProbe
        let cleanup: () -> Void
    }
}

final class CredentialPreviewProbe: @unchecked Sendable {
    struct Snapshot {
        var requests: [String] = []
        var authenticatedCallbacks = 0
    }
    private let lock = NSLock()
    private var state = Snapshot()
    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return state
    }
    func recordRequest(_ path: String) {
        lock.lock(); defer { lock.unlock() }
        state.requests.append(path)
    }
    func recordAuthenticatedCallback() {
        lock.lock(); defer { lock.unlock() }
        state.authenticatedCallbacks += 1
    }
}

private final class CredentialPreviewProbeRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var probes: [String: CredentialPreviewProbe] = [:]
    func set(_ probe: CredentialPreviewProbe?, host: String) {
        lock.lock(); defer { lock.unlock() }
        probes[host] = probe
    }
    func probe(host: String) -> CredentialPreviewProbe? {
        lock.lock(); defer { lock.unlock() }
        return probes[host]
    }
}

/// Every request in this ephemeral session is intercepted; no fixture can fall
/// through to a live backend even if a production endpoint changes.
private final class CredentialPreviewURLProtocol: URLProtocol {
    static let registry = CredentialPreviewProbeRegistry()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let host = url.host, let probe = Self.registry.probe(host: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        probe.recordRequest(url.path)
        guard url.path == "/v1/user/me",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let data = Data("""
        {"user":{"id":"fixture-user","email":"fixture@example.invalid","displayName":"Fixture profile","createdAt":1700000000}}
        """.utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
