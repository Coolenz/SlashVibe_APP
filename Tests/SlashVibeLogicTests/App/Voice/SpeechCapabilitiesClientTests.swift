import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

private final class CapsMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    nonisolated(unsafe) static var capturedTimeoutInterval: TimeInterval?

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

@Suite("SpeechCapabilitiesClient", .serialized)
struct SpeechCapabilitiesClientTests {
    /// Synthetic wire-shape response body (pseudonyms, deliberately decoupled from the real backend lineup): regression for the top-level decode once missing
    /// CodingKeys, which looked up keys in camelCase and so always produced invalidResponse. Assertions only check the shape and do not pin real provider names.
    /// The server still broadcasts termExtractionProviders (the client does not consume it; decoding ignores it).
    private static let liveQASBody = """
        {"asrProviders":[{"name":"asr-alpha","models":["alpha-rt"],"languages":["zh","en"],"maxHotWords":500,"maxHotWordItemChars":30,"maxHotWordChars":10000,"sampleRates":[16000,48000,44100],"maxSessionSeconds":300},{"name":"asr-bravo","models":["bravo-rt"],"languages":["zh","en"],"maxHotWords":500,"maxHotWordItemChars":30,"maxHotWordChars":0,"sampleRates":[16000,48000,44100],"maxSessionSeconds":300}],"polishProviders":[{"name":"polish-beta","models":["beta-1","beta-2"]}],"termExtractionProviders":[{"name":"term-gamma","models":["gamma-lite","gamma-pro"]}],"polishScenes":["ai","email","chat","other"],"timeouts":{"handshakeMs":10000,"firstAudioMs":10000,"audioIdleMs":8000,"noSpeechMs":10000,"maxSessionMs":300000,"finalizeSettleMs":15000,"polishMs":30000}}
        """

    /// When the server has no scene templates configured, a Go nil slice is sent down as null — decoded as an empty list (= scene polish not supported).
    private static let nullScenesBody = """
        {"asrProviders":[{"name":"asr-alpha","models":["alpha-rt"],"languages":["zh","en"],"maxHotWords":500,"maxHotWordItemChars":30,"maxHotWordChars":10000,"sampleRates":[16000],"maxSessionSeconds":300}],"polishProviders":[{"name":"polish-beta","models":["beta-1"]}],"polishScenes":null,"timeouts":{"handshakeMs":10000,"firstAudioMs":10000,"audioIdleMs":8000,"noSpeechMs":10000,"maxSessionMs":300000,"finalizeSettleMs":15000,"polishMs":30000}}
        """

    /// Old-shape response body missing the hot-word triple-limit fields: rejected as a contract violation, no silent fallback.
    private static let staleBodyMissingHotWordLimits = """
        {"asrProviders":[{"name":"asr-alpha","models":["alpha-rt"],"languages":["zh","en"],"maxHotWords":500,"sampleRates":[16000],"maxSessionSeconds":300}],"polishProviders":[{"name":"polish-beta","models":["beta-1"]}],"polishScenes":["ai","email","chat","other"],"timeouts":{"handshakeMs":10000,"firstAudioMs":10000,"audioIdleMs":8000,"noSpeechMs":10000,"maxSessionMs":300000,"finalizeSettleMs":15000,"polishMs":30000}}
        """

    @Test
    func decodesCamelCaseServerBodyIntoDomainCapabilities() async throws {
        let caps = try await loadCapabilities(body: Self.liveQASBody)

        #expect(caps.asrProviders.map(\.name) == [TestFixtures.Fake.asrProviderName, TestFixtures.Fake.asrProviderNameB])
        #expect(caps.asrProviders.first?.models == [TestFixtures.Fake.asrModelName])
        #expect(caps.asrProviders.first?.maxHotWords == 500)
        #expect(caps.asrProviders.first?.maxHotWordItemChars == 30)
        #expect(caps.asrProviders.first?.maxHotWordChars == 10_000)
        #expect(caps.asrProviders.last?.maxHotWordChars == 0)   // asr-bravo: 0 = unlimited
        #expect(caps.asrProviders.first?.sampleRates == [16_000, 48_000, 44_100])
        #expect(caps.asrProviders.first?.maxSessionSeconds == 300)
        #expect(caps.polishProviders == [PolishProviderCapability(
            name: TestFixtures.Fake.polishProviderName,
            models: [TestFixtures.Fake.polishModelName, TestFixtures.Fake.polishModelNameB]
        )])
        #expect(caps.polishScenes == ["ai", "email", "chat", "other"])
        #expect(caps.timeouts.handshake == .seconds(10))
        #expect(caps.timeouts.audioIdle == .seconds(8))
        #expect(caps.timeouts.maxSession == .seconds(300))
        #expect(caps.timeouts.finalizeSettle == .seconds(15))
        #expect(caps.timeouts.polish == .seconds(30))
    }

    @Test
    func nullPolishScenesDecodesAsUnsupported() async throws {
        let caps = try await loadCapabilities(body: Self.nullScenesBody)
        #expect(caps.polishScenes.isEmpty)
    }

    /// Style level matrix decoding: rawValue → StyleLevel; structured level (all four non-ai scenes enabled);
    /// unknown level values are filtered (forward compatible); a missing key = not broadcast (nil, treated as formal level only).
    @Test
    func decodesPolishStyleLevelsMatrix() async throws {
        let body = """
        {"asrProviders":[{"name":"asr-alpha","models":["alpha-rt"],"languages":["zh"],"maxHotWords":0,"maxHotWordItemChars":30,"maxHotWordChars":0,"sampleRates":[16000],"maxSessionSeconds":300}],"polishProviders":[{"name":"polish-beta","models":["beta-1"]}],"polishScenes":["ai","email"],"polishStyleLevels":{"ai":["formal"],"email":["formal","casual","excited","structured","future-style"]},"timeouts":{"handshakeMs":10000,"firstAudioMs":10000,"audioIdleMs":8000,"noSpeechMs":10000,"maxSessionMs":300000,"finalizeSettleMs":15000,"polishMs":30000}}
        """
        let caps = try await loadCapabilities(body: body)
        let levels = try #require(caps.polishStyleLevels)
        #expect(levels["ai"] == [.formal])
        #expect(levels["email"] == [.formal, .casual, .excited, .structured])  // unknown future-style is filtered

        let absent = try await loadCapabilities(body: Self.nullScenesBody)
        #expect(absent.polishStyleLevels == nil)
    }

    @Test
    func staleBodyMissingHotWordLimitsIsRejected() async throws {
        do {
            _ = try await loadCapabilities(body: Self.staleBodyMissingHotWordLimits)
            Issue.record("expected invalidResponse for stale body")
        } catch let error as SpeechCapabilitiesError {
            guard case .invalidResponse = error else {
                Issue.record("expected .invalidResponse, got \(error)")
                return
            }
        }
    }

    @Test
    func fetchCarriesNetworkBudgetAsRequestTimeout() async throws {
        CapsMockURLProtocol.capturedTimeoutInterval = nil
        CapsMockURLProtocol.handler = { request in
            CapsMockURLProtocol.capturedTimeoutInterval = request.timeoutInterval
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(Self.liveQASBody.utf8))
        }
        defer {
            CapsMockURLProtocol.handler = nil
            CapsMockURLProtocol.capturedTimeoutInterval = nil
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CapsMockURLProtocol.self]
        let client = SpeechCapabilitiesClient(
            endpoint: TestFixtures.capabilitiesURL,
            authenticatedSession: AuthenticatedURLSession(
                accessTokenProvider: MockAuthTokenSource(token: "caps-test"),
                session: URLSession(configuration: configuration)
            )
        )

        _ = try await client.load()

        // The network budget on a cache miss lands on the request (fails at the deadline, does not wait for URLSession's default ~60s)
        #expect(CapsMockURLProtocol.capturedTimeoutInterval == 3)
    }

    private func loadCapabilities(body: String) async throws -> SpeechCapabilities {
        CapsMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(body.utf8))
        }
        defer { CapsMockURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CapsMockURLProtocol.self]
        let client = SpeechCapabilitiesClient(
            endpoint: TestFixtures.capabilitiesURL,
            authenticatedSession: AuthenticatedURLSession(
                accessTokenProvider: MockAuthTokenSource(token: "caps-test"),
                session: URLSession(configuration: configuration)
            )
        )
        return try await client.load()
    }

    @Test
    func serverErrorBodyMapsToServerError() async throws {
        CapsMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 401,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"code":"AUTH_TOKEN_INVALID","message":"invalid access token"}"#.utf8))
        }
        defer { CapsMockURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CapsMockURLProtocol.self]
        let client = SpeechCapabilitiesClient(
            endpoint: TestFixtures.capabilitiesURL,
            authenticatedSession: AuthenticatedURLSession(
                accessTokenProvider: MockAuthTokenSource(token: "caps-test"),
                session: URLSession(configuration: configuration)
            )
        )

        do {
            _ = try await client.load()
            Issue.record("expected server error")
        } catch let error as SpeechCapabilitiesError {
            guard case .server(let code, _) = error else {
                Issue.record("expected .server, got \(error)")
                return
            }
            #expect(code == "AUTH_TOKEN_INVALID")
        }
    }
}
