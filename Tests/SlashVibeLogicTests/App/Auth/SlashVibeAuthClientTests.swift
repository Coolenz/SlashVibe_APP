import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

private final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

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

private func makeMockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    return URLSession(configuration: configuration)
}

@Suite("SlashVibeAuthClient", .serialized)
struct SlashVibeAuthClientTests {
    /// Token endpoint decoding: refresh gives a new access token.
    @Test
    func parsesRefreshEndpointResponse() async throws {
        MockURLProtocol.handler = { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/v1/auth/refresh")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(#"{"access_token":"access-new","token_type":"Bearer","expires_in":3600}"#.utf8))
        }

        let client = SlashVibeAuthClient(
            authBaseURL: URL(string: TestFixtures.authBaseURL)!,
            userBaseURL: URL(string: TestFixtures.userBaseURL)!,
            session: makeMockSession(),
            recipientPolicy: TestFixtures.recipientPolicy
        )

        let token = try await client.refresh(refreshToken: "refresh-xyz")
        #expect(token == "access-new")
    }

    @Test
    func refreshFailureMapsToServerErrorWithAuthCode() async throws {
        let responseBody = """
        {"code":"AUTH_REFRESH_INVALID","message":"invalid or expired refresh token"}
        """
        MockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 401,
                httpVersion: nil,
                headerFields: nil
            )!
            return (response, Data(responseBody.utf8))
        }

        let client = SlashVibeAuthClient(
            authBaseURL: URL(string: TestFixtures.authBaseURL)!,
            userBaseURL: URL(string: TestFixtures.userBaseURL)!,
            session: makeMockSession(),
            recipientPolicy: TestFixtures.recipientPolicy
        )

        do {
            _ = try await client.refresh(refreshToken: "refresh-xyz")
            Issue.record("Expected refresh to throw")
        } catch let error as SlashVibeAuthError {
            #expect(error == .server(code: "AUTH_REFRESH_INVALID", message: "invalid or expired refresh token"))
            #expect(error.isSessionInvalidating)
        }
    }

}

@Suite("JWTPayloadReader")
struct JWTPayloadReaderTests {
    @Test
    func readsExpirationFromJWT() {
        let header = Data("{}".utf8).base64EncodedString()
        let payload = Data("{\"exp\":1700000000}".utf8).base64EncodedString()
        let token = "\(header).\(payload).signature"
        let date = JWTPayloadReader.expirationDate(for: token)
        #expect(date == Date(timeIntervalSince1970: 1_700_000_000))
    }
}
