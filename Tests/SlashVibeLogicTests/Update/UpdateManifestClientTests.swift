import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeInfrastructure
import SlashVibeDomain

private final class ManifestMockURLProtocol: URLProtocol {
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

/// Under URLProtocol the request body goes through httpBodyStream (httpBody is nil); drain it here to recover the bytes.
private func requestBodyData(of request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    let bufferSize = 4096
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }
    while stream.hasBytesAvailable {
        let read = stream.read(buffer, maxLength: bufferSize)
        guard read > 0 else { break }
        data.append(buffer, count: read)
    }
    return data
}

@Suite(.serialized)
struct UpdateManifestClientTests {
    private static let endpoint = URL(string: "https://api.example.com/v1/update/check")!

    private func makeClient(tokenProvider: MockAuthTokenSource = MockAuthTokenSource()) -> UpdateManifestClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ManifestMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return UpdateManifestClient(
            endpoint: Self.endpoint,
            authenticatedSession: AuthenticatedURLSession(
                accessTokenProvider: tokenProvider, session: session,
                recipientPolicy: TokenRecipientPolicy(allowedDomains: ["example.com"], allowsLoopback: false))
        )
    }

    private static func httpResponse(status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }

    private static func installHandler(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) {
        ManifestMockURLProtocol.handler = handler
    }

    @Test
    func postsAppVersionAndChannelAndDecodesManifest() async throws {
        try await confirmation { received in
            Self.installHandler { request in
                #expect(request.url == Self.endpoint)
                #expect(request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer mock-token")
                let body = requestBodyData(of: request)
                let decoded = try JSONSerialization.jsonObject(with: body) as? [String: String]
                #expect(decoded?["appVersion"] == "0.3.6")
                #expect(decoded?["channel"] == "prod")
                received()
                return (Self.httpResponse(status: 200), Data(#"{"deviceSets":[]}"#.utf8))
            }
            let manifest = try await makeClient().fetchManifest(appVersion: "0.3.6", channel: .prod)
            #expect(manifest.app == nil)
            #expect(manifest.deviceSets.isEmpty)
        }
    }

    @Test
    func non2xxMapsToServerRejected() async throws {
        Self.installHandler { _ in (Self.httpResponse(status: 503), Data()) }
        do {
            _ = try await makeClient().fetchManifest(appVersion: "0.3.6", channel: .qas)
            Issue.record("expected serverRejected")
        } catch let error as UpdateManifestError {
            #expect(error == .serverRejected(503))
        }
    }

    @Test
    func undecodableBodyMapsToMalformedResponse() async throws {
        Self.installHandler { _ in (Self.httpResponse(status: 200), Data("{\"oops\":".utf8)) }
        do {
            _ = try await makeClient().fetchManifest(appVersion: "0.3.6", channel: .prod)
            Issue.record("expected malformedResponse")
        } catch let error as UpdateManifestError {
            guard case .malformedResponse = error else {
                Issue.record("expected malformedResponse, got \(error)")
                return
            }
        }
    }

    @Test
    func unreachableNetworkMapsToOffline() async throws {
        Self.installHandler { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await makeClient().fetchManifest(appVersion: "0.3.6", channel: .prod)
            Issue.record("expected offline")
        } catch let error as UpdateManifestError {
            #expect(error == .offline)
        }
    }

}
