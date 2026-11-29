import Foundation
import SlashVibeDomain

public enum AuthenticatedURLSessionError: LocalizedError, Equatable {
    case invalidResponse
    case unauthorized(httpStatusCode: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Authenticated request returned a non-HTTP response."
        case .unauthorized(let httpStatusCode):
            return "Authenticated request was rejected with HTTP \(httpStatusCode)."
        }
    }
}

/// Cross-cutting Bearer auth for SlashVibe backend HTTP and WebSocket handshakes.
/// 401 → `AuthTokenSource.refresh()` → retry once; if the refresh fails, the caller maps it to "sign-in required again".
public struct AuthenticatedURLSession: Sendable {
    private let accessTokenProvider: any AuthTokenSource
    private let session: URLSession
    private let recipientPolicy: TokenRecipientPolicy

    public init(
        accessTokenProvider: any AuthTokenSource,
        session: URLSession = .shared,
        recipientPolicy: TokenRecipientPolicy = .official
    ) {
        self.accessTokenProvider = accessTokenProvider
        self.session = session
        self.recipientPolicy = recipientPolicy
    }

    /// Throws ``TokenRecipientNotAllowedError`` when the target host is not on the allowlist, without reading the token.
    public func applyAuthorization(to request: inout URLRequest) async throws {
        guard recipientPolicy.permits(request.url) else {
            SlashVibeLog.log(
                "refused to attach credentials host=\(request.url?.host ?? "?")",
                category: .auth,
                level: .error
            )
            throw TokenRecipientNotAllowedError(url: request.url)
        }
        let token = try await accessTokenProvider.currentToken()
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }

    public func authorizedRequest(url: URL, timeoutInterval: TimeInterval = 20) async throws -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutInterval
        try await applyAuthorization(to: &request)
        return request
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await dataWithAuthRetry(request, didRetryAfterUnauthorized: false)
    }

    public func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        try await bytesWithAuthRetry(request, didRetryAfterUnauthorized: false)
    }

    public func openWebSocketHandshake(
        url: URL,
        urlSession: URLSession,
        timeoutInterval: TimeInterval = 20,
        taskCompletionGrace: TimeInterval = 2,
        connect: (URLRequest, URLSession) async throws -> Void
    ) async throws {
        try await openWebSocketHandshake(
            url: url,
            urlSession: urlSession,
            timeoutInterval: timeoutInterval,
            taskCompletionGrace: taskCompletionGrace,
            didRetryAfterUnauthorized: false,
            connect: connect
        )
    }

    private func dataWithAuthRetry(
        _ request: URLRequest,
        didRetryAfterUnauthorized: Bool
    ) async throws -> (Data, HTTPURLResponse) {
        var authorizedRequest = request
        try await applyAuthorization(to: &authorizedRequest)

        let (data, response) = try await session.data(for: authorizedRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AuthenticatedURLSessionError.invalidResponse
        }

        if httpResponse.statusCode == 401, !didRetryAfterUnauthorized {
            SlashVibeLog.log(
                "authenticated request rejected 401 path=\(request.url?.path ?? "?"), refreshing token and retrying",
                category: .auth,
                level: .warning
            )
            _ = try await accessTokenProvider.refresh()
            return try await dataWithAuthRetry(request, didRetryAfterUnauthorized: true)
        }

        return (data, httpResponse)
    }

    private func bytesWithAuthRetry(
        _ request: URLRequest,
        didRetryAfterUnauthorized: Bool
    ) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        var authorizedRequest = request
        try await applyAuthorization(to: &authorizedRequest)

        let (bytes, response) = try await session.bytes(for: authorizedRequest)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AuthenticatedURLSessionError.invalidResponse
        }

        if httpResponse.statusCode == 401, !didRetryAfterUnauthorized {
            SlashVibeLog.log(
                "authenticated bytes request rejected 401 path=\(request.url?.path ?? "?"), refreshing token and retrying",
                category: .auth,
                level: .warning
            )
            _ = try await accessTokenProvider.refresh()
            return try await bytesWithAuthRetry(request, didRetryAfterUnauthorized: true)
        }

        return (bytes, httpResponse)
    }

    private func openWebSocketHandshake(
        url: URL,
        urlSession: URLSession,
        timeoutInterval: TimeInterval,
        taskCompletionGrace: TimeInterval,
        didRetryAfterUnauthorized: Bool,
        connect: (URLRequest, URLSession) async throws -> Void
    ) async throws {
        let statusCapture = WebSocketHandshakeHTTPStatusCapture(completionGrace: taskCompletionGrace)
        let handshakeConfiguration = URLSessionConfiguration.ephemeral
        handshakeConfiguration.protocolClasses = urlSession.configuration.protocolClasses
        handshakeConfiguration.timeoutIntervalForRequest = max(
            urlSession.configuration.timeoutIntervalForRequest,
            timeoutInterval
        )
        let handshakeSession = URLSession(
            configuration: handshakeConfiguration,
            delegate: statusCapture,
            delegateQueue: nil
        )
        defer { handshakeSession.finishTasksAndInvalidate() }

        do {
            let request = try await authorizedRequest(url: url, timeoutInterval: timeoutInterval)
            try await connect(request, handshakeSession)
        } catch {
            if case AuthenticatedURLSessionError.unauthorized(let httpStatusCode) = error,
               httpStatusCode == 401,
               !didRetryAfterUnauthorized {
                SlashVibeLog.log(
                    "ws handshake rejected 401 url=\(url.path), refreshing token and retrying",
                    category: .auth,
                    level: .warning
                )
                _ = try await accessTokenProvider.refresh()
                try await openWebSocketHandshake(
                    url: url,
                    urlSession: urlSession,
                    timeoutInterval: timeoutInterval,
                    taskCompletionGrace: taskCompletionGrace,
                    didRetryAfterUnauthorized: true,
                    connect: connect
                )
                return
            }

            await statusCapture.waitForTaskCompletion()
            if statusCapture.unauthorizedErrorIfNeeded() != nil,
               !didRetryAfterUnauthorized {
                SlashVibeLog.log(
                    "ws handshake 401 via status capture url=\(url.path), refreshing token and retrying",
                    category: .auth,
                    level: .warning
                )
                _ = try await accessTokenProvider.refresh()
                try await openWebSocketHandshake(
                    url: url,
                    urlSession: urlSession,
                    timeoutInterval: timeoutInterval,
                    taskCompletionGrace: taskCompletionGrace,
                    didRetryAfterUnauthorized: true,
                    connect: connect
                )
                return
            }
            throw error
        }
    }
}
