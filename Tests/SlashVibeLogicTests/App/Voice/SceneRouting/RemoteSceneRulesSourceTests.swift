import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

private final class SceneRulesMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("RemoteSceneRulesSource", .serialized)
struct RemoteSceneRulesStoreTests {
    private static let bundleRules = SceneRules(
        recognizedApps: [RecognizedApp(appName: "BundleApp", bundleIds: ["com.bundle"])],
        aiPatterns: ["bundle.ai"],
        emailPatterns: ["bundle.email"],
        workImPatterns: ["bundle.workIm"],
        personalChatPatterns: ["bundle.chat"],
        browserUrlReaders: ["com.bundle.browser"]
    )

    private static let remoteBody = """
        {"version":2,"generatedAt":"2026-08-19T00:00:00Z","rules":{"recognizedApps":[{"appName":"RemoteApp","bundleIds":["com.remote"],"url":"remote.com"}],"aiPatterns":["remote.ai"],"emailPatterns":["remote.email"],"workImPatterns":["remote.workIm"],"personalChatPatterns":["remote.chat"],"browserUrlReaders":["com.remote.browser"]}}
        """

    private func makeStore(ttl: Duration = .seconds(60)) -> RemoteSceneRulesSource {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SceneRulesMockURLProtocol.self]
        return RemoteSceneRulesSource(
            endpoint: TestFixtures.sceneRulesURL,
            authenticatedSession: AuthenticatedURLSession(
                accessTokenProvider: MockAuthTokenSource(token: "scene-rules-test"),
                session: URLSession(configuration: configuration)
            ),
            bundleRules: Self.bundleRules,
            ttl: ttl
        )
    }

    @Test
    func coldStartReturnsBundleRulesImmediately() async {
        // No handler set → the remote request fails; currentRules should return the bundled fallback immediately
        SceneRulesMockURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        defer { SceneRulesMockURLProtocol.handler = nil }

        let store = makeStore()
        let rules = await store.currentRules()
        #expect(rules.aiPatterns == ["bundle.ai"])
        #expect(rules.recognizedApps.first?.appName == "BundleApp")
    }

    @Test
    func forceRefreshReplacesWithRemoteRules() async {
        SceneRulesMockURLProtocol.handler = { _ in
            let response = HTTPURLResponse(
                url: TestFixtures.sceneRulesURL,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["ETag": #"W/"scene-rules-v2""#]
            )!
            return (response, Data(Self.remoteBody.utf8))
        }
        defer { SceneRulesMockURLProtocol.handler = nil }

        let store = makeStore()
        await store.forceRefresh()
        let rules = await store.currentRules()
        #expect(rules.aiPatterns == ["remote.ai"])
        #expect(rules.recognizedApps.first?.appName == "RemoteApp")
        #expect(rules.browserUrlReaders == ["com.remote.browser"])
    }

    @Test
    func ttlExpiryReturnsStaleThenRefreshesInBackground() async throws {
        SceneRulesMockURLProtocol.handler = { _ in
            let response = HTTPURLResponse(
                url: TestFixtures.sceneRulesURL,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["ETag": #"W/"scene-rules-v2""#]
            )!
            return (response, Data(Self.remoteBody.utf8))
        }
        defer { SceneRulesMockURLProtocol.handler = nil }

        // TTL is extremely short (1ms): the first forceRefresh fetches remote, after which the TTL expires immediately
        let store = makeStore(ttl: .milliseconds(1))
        await store.forceRefresh()

        // After the TTL expires currentRules should return the old value (remote), with an async background refresh
        let rules = await store.currentRules()
        #expect(rules.aiPatterns == ["remote.ai"])
    }

    @Test
    func serverErrorKeepsExistingRules() async {
        SceneRulesMockURLProtocol.handler = { _ in
            let response = HTTPURLResponse(
                url: TestFixtures.sceneRulesURL,
                statusCode: 500,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"code":"INTERNAL","message":"boom"}"#.utf8))
        }
        defer { SceneRulesMockURLProtocol.handler = nil }

        let store = makeStore()
        await store.forceRefresh()
        let rules = await store.currentRules()
        // A remote failure keeps the bundled fallback
        #expect(rules.aiPatterns == ["bundle.ai"])
    }
}
