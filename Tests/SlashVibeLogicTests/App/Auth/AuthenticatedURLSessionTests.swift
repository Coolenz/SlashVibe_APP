import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

private final class AuthMockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var requestCount = 0
    nonisolated(unsafe) static var handler: ((URLRequest, Int) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.requestCount += 1
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        do {
            let (response, data) = try handler(request, Self.requestCount)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeMockURLSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [AuthMockURLProtocol.self]
    return URLSession(configuration: configuration)
}

private func urlWithQuery(_ url: URL, name: String, value: String) -> URL {
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: name, value: value)]
    return components.url!
}

/// The token is only allowed in `Authorization: Bearer` and must not enter the URL / query (including when it would be appended to an existing query).
private func expectBearerHeaderWithoutTokenInQuery(_ request: URLRequest, token: String) {
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
    let urlString = request.url?.absoluteString ?? ""
    #expect(!urlString.contains(token))

    let queryNames = Set(
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?
            .map(\.name) ?? []
    )
    #expect(queryNames.isDisjoint(with: ["token", "access_token", "authorization", "auth"]))
}

@Suite("AuthenticatedURLSession", .serialized)
struct AuthenticatedURLSessionTests {
    @Test
    func dataRetriesAfterHTTP401() async throws {
        AuthMockURLProtocol.requestCount = 0
        AuthMockURLProtocol.handler = { request, attempt in
            if attempt == 1 {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-old")
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 401,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (response, Data())
            }

            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer refreshed-token")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data("ok".utf8))
        }

        let tokenProvider = MockAuthTokenSource(token: "access-old")
        let authenticatedSession = AuthenticatedURLSession(
            accessTokenProvider: tokenProvider,
            session: makeMockURLSession()
        )

        var request = URLRequest(url: TestFixtures.capabilitiesURL)
        request.httpMethod = "POST"

        let (data, response) = try await authenticatedSession.data(for: request)
        #expect(response.statusCode == 200)
        #expect(String(data: data, encoding: .utf8) == "ok")
        #expect(AuthMockURLProtocol.requestCount == 2)
        #expect(await tokenProvider.refreshCount() == 1)
    }

    @Test
    func openWebSocketHandshakeRetriesAfterHTTP401() async throws {
        let tokenProvider = MockAuthTokenSource(token: "access-old")
        let authenticatedSession = AuthenticatedURLSession(accessTokenProvider: tokenProvider)

        var connectAttempts = 0
        try await authenticatedSession.openWebSocketHandshake(
            url: TestFixtures.asrWebSocketURL,
            urlSession: .shared
        ) { request, _ in
            connectAttempts += 1
            if connectAttempts == 1 {
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access-old")
                throw AuthenticatedURLSessionError.unauthorized(httpStatusCode: 401)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer refreshed-token")
        }

        #expect(connectAttempts == 2)
        #expect(await tokenProvider.refreshCount() == 1)
    }

    @Test
    func openWebSocketHandshakeDoesNotRetryHTTP403() async throws {
        let tokenProvider = MockAuthTokenSource(token: "access-old")
        let authenticatedSession = AuthenticatedURLSession(accessTokenProvider: tokenProvider)

        await #expect(throws: AuthenticatedURLSessionError.self) {
            try await authenticatedSession.openWebSocketHandshake(
                url: TestFixtures.asrWebSocketURL,
                urlSession: .shared,
                taskCompletionGrace: 0.05
            ) { _, _ in
                throw AuthenticatedURLSessionError.unauthorized(httpStatusCode: 403)
            }
        }

        #expect(await tokenProvider.refreshCount() == 0)
    }
}

@Suite("WebSocketHandshakeHTTPStatusCapture", .serialized)
struct WebSocketHandshakeHTTPStatusCaptureTests {
        @Test
    func applyAuthorizationDoesNotPutTokenInQuery() async throws {
        let tokenProvider = MockAuthTokenSource(token: "access-test")
        let authenticatedSession = AuthenticatedURLSession(accessTokenProvider: tokenProvider)

        var request = URLRequest(url: urlWithQuery(TestFixtures.capabilitiesURL, name: "lang", value: "zh"))
        try await authenticatedSession.applyAuthorization(to: &request)

        expectBearerHeaderWithoutTokenInQuery(request, token: "access-test")
        #expect(request.url?.query == "lang=zh")
    }
}
