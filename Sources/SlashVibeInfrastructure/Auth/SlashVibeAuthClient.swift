import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public struct SlashVibeUserProfile: Equatable, Sendable {
    public let id: String
    public let email: String
    public let displayName: String

    public init(id: String, email: String, displayName: String) {
        self.id = id
        self.email = email
        self.displayName = displayName
    }
}

/// Auth error of the new backend (`{code, message}`; code is a stable business code, used directly as the i18n key).
public enum SlashVibeAuthError: LocalizedError, Equatable {
    case invalidResponse
    case server(code: String, message: String)
    case missingTokens
    case missingRefreshToken

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "SlashVibe auth service returned an invalid response."
        case .server(let code, let message):
            return "[\(code)] \(message)"
        case .missingTokens:
            return "SlashVibe auth service did not return the expected tokens."
        case .missingRefreshToken:
            return "No SlashVibe refresh token is stored."
        }
    }

    /// Session invalid → clear the token and guide to sign in again (refresh failed / token rejected / expired).
    public var isSessionInvalidating: Bool {
        switch self {
        case .missingRefreshToken:
            return true
        case .server(let code, _):
            return SlashVibeAuthError.sessionInvalidatingCodes.contains(code)
        case .invalidResponse, .missingTokens:
            return false
        }
    }

    private static let sessionInvalidatingCodes: Set<String> = [
        "AUTH_UNAUTHORIZED",
        "AUTH_TOKEN_INVALID",
        "AUTH_TOKEN_EXPIRED",
        "AUTH_REFRESH_INVALID",
    ]
}

public struct SlashVibeAuthClient: Sendable {
    private let authBaseURL: URL   // dev-auth-api (in production replaced by the Cognito SDK; the client does not connect directly)
    private let userBaseURL: URL   // user-api
    private let session: URLSession
    private let recipientPolicy: TokenRecipientPolicy

    public init(
        authBaseURL: URL = BackendEndpointConfiguration.Auth.refreshURL(from: BackendEndpointConfiguration.defaultAuthOrigin).deletingLastPathComponent(),
        userBaseURL: URL = BackendEndpointConfiguration.User.meURL(from: BackendEndpointConfiguration.defaultUserOrigin).deletingLastPathComponent(),
        session: URLSession = .shared,
        recipientPolicy: TokenRecipientPolicy = .official
    ) {
        self.authBaseURL = authBaseURL
        self.userBaseURL = userBaseURL
        self.session = session
        self.recipientPolicy = recipientPolicy
    }

    public func refresh(refreshToken: String) async throws -> String {
        let url = authBaseURL.appendingPathComponent("refresh")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(RefreshRequestBody(refreshToken: refreshToken))

        let data = try await send(request)
        let response = try JSONDecoder().decode(RefreshResponseBody.self, from: data)
        guard !response.accessToken.isEmpty else {
            throw SlashVibeAuthError.missingTokens
        }
        return response.accessToken
    }

    public func fetchCurrentUser(accessToken: String) async throws -> SlashVibeUserProfile {
        let url = userBaseURL.appendingPathComponent("me")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let data = try await send(request)
        let response = try JSONDecoder().decode(MeResponseBody.self, from: data)
        return SlashVibeUserProfile(
            id: response.user.id,
            email: response.user.email,
            displayName: response.user.displayName
        )
    }

    private func send(_ request: URLRequest) async throws -> Data {
        // Every request of this client carries credentials (refresh token, Bearer or authorization code).
        guard recipientPolicy.permits(request.url) else {
            throw TokenRecipientNotAllowedError(url: request.url)
        }
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SlashVibeAuthError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw Self.serverError(from: data, fallbackMessage: "Auth request failed with status \(httpResponse.statusCode).")
        }
        return data
    }

    private static func serverError(from data: Data, fallbackMessage: String) -> SlashVibeAuthError {
        guard let payload = try? JSONDecoder().decode(ErrorResponseBody.self, from: data) else {
            return .server(code: "AUTH_UNKNOWN", message: fallbackMessage)
        }
        return .server(code: payload.code, message: payload.message)
    }
}

extension SlashVibeAuthClient: AuthorizationCodeExchangePort {
    /// `POST /v1/auth/token`; for the convention see docs/modules/Auth/browser-sign-in.md"Token exchange".
    public func exchange(_ grant: AuthorizationCodeGrant) async throws -> AuthTokenPair {
        let url = authBaseURL.appendingPathComponent("token")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(TokenExchangeRequestBody(grant: grant))

        let data: Data
        do {
            data = try await send(request)
        } catch let error as TokenRecipientNotAllowedError {
            throw AuthorizationCodeExchangeError.recipientNotAllowed(host: error.host)
        } catch is URLError {
            throw AuthorizationCodeExchangeError.transport
        } catch SlashVibeAuthError.server(let code, _) {
            throw code == Self.invalidGrantCode
                ? AuthorizationCodeExchangeError.invalidGrant
                : AuthorizationCodeExchangeError.rejected(code: code)
        } catch {
            throw AuthorizationCodeExchangeError.invalidResponse
        }
        guard let body = try? JSONDecoder().decode(TokenResponseBody.self, from: data),
              !body.accessToken.isEmpty, !body.refreshToken.isEmpty else {
            throw AuthorizationCodeExchangeError.invalidResponse
        }
        return AuthTokenPair(accessToken: body.accessToken, refreshToken: body.refreshToken)
    }

    static let invalidGrantCode = "AUTH_GRANT_INVALID"
}

private struct TokenExchangeRequestBody: Encodable {
    let grantType = "authorization_code"
    let code: String
    let codeVerifier: String
    let redirectURI: String
    let clientID: String

    init(grant: AuthorizationCodeGrant) {
        code = grant.code
        codeVerifier = grant.codeVerifier
        redirectURI = grant.redirectURI.absoluteString
        clientID = grant.clientID
    }

    enum CodingKeys: String, CodingKey {
        case grantType = "grant_type"
        case code
        case codeVerifier = "code_verifier"
        case redirectURI = "redirect_uri"
        case clientID = "client_id"
    }
}
private struct RefreshRequestBody: Encodable {
    let refreshToken: String

    enum CodingKeys: String, CodingKey {
        case refreshToken = "refresh_token"
    }
}

private struct TokenResponseBody: Decodable {
    let accessToken: String
    let refreshToken: String
    let tokenType: String
    let expiresIn: Int64

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
    }
}

private struct RefreshResponseBody: Decodable {
    let accessToken: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
    }
}

private struct MeResponseBody: Decodable {
    let user: UserBody
}

private struct UserBody: Decodable {
    let id: String
    let email: String
    let displayName: String
}

private struct ErrorResponseBody: Decodable {
    let code: String
    let message: String
}
