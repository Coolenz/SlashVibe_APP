import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Manifest client (`POST /v1/update/check`, Bearer auth + 401 refresh retry carried by
/// `AuthenticatedURLSession`). A not-logged-in error is thrown as is to the caller to skip silently,
/// and is not folded into `UpdateManifestError` — an auth failure and a "check failed" are two distinct user semantics.
public struct UpdateManifestClient: UpdateManifestSource, Sendable {
    private let endpoint: URL
    private let authenticatedSession: AuthenticatedURLSession

    public init(endpoint: URL, authenticatedSession: AuthenticatedURLSession) {
        self.endpoint = endpoint
        self.authenticatedSession = authenticatedSession
    }

    public func fetchManifest(appVersion: String, channel: UpdateChannel) async throws -> UpdateManifest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(UpdateCheckRequestBody(appVersion: appVersion, channel: channel))
        SlashVibeLog.log(
            "update check request \(endpoint.host ?? "?")\(endpoint.path) appVersion=\(appVersion) channel=\(channel.rawValue)",
            category: .update,
            level: .debug)

        let (data, response): (Data, HTTPURLResponse)
        do {
            (data, response) = try await authenticatedSession.data(for: request)
        } catch let error as URLError {
            throw Self.translateTransport(error)
        } catch let error as AuthenticatedURLSessionError {
            throw UpdateManifestError.requestFailed(error.localizedDescription)
        }

        guard (200..<300).contains(response.statusCode) else {
            SlashVibeLog.log(
                "update check rejected status=\(response.statusCode) body=\(Self.bodySnippet(data))",
                category: .update,
                level: .error)
            throw UpdateManifestError.serverRejected(response.statusCode)
        }

        do {
            let manifest = try JSONDecoder().decode(UpdateManifest.self, from: data)
            SlashVibeLog.log(
                "update manifest decoded app=\(manifest.app?.version ?? "none") deviceSets=\(manifest.deviceSets.count)",
                category: .update,
                level: .debug)
            return manifest
        } catch {
            SlashVibeLog.log(
                "update manifest decode failed: \(error.localizedDescription) body=\(Self.bodySnippet(data))",
                category: .update,
                level: .error)
            throw UpdateManifestError.malformedResponse("manifest decode failed: \(error.localizedDescription)")
        }
    }

    /// The response body is truncated into the log; the manifest is public distribution data and contains no credentials.
    private static func bodySnippet(_ data: Data) -> String {
        String(data: data.prefix(200), encoding: .utf8) ?? "<\(data.count) bytes>"
    }

    /// Being offline (local network unreachable) is classified separately; other transport-layer failures (timeout/interruption) fall under requestFailed and are retryable.
    private static func translateTransport(_ error: URLError) -> UpdateManifestError {
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        default:
            return .requestFailed(error.localizedDescription)
        }
    }
}

private struct UpdateCheckRequestBody: Codable {
    let appVersion: String
    let channel: UpdateChannel
}
