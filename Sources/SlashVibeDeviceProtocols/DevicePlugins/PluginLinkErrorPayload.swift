import Foundation

/// Host → plugin error frame; the host closes the connection right after sending.
public struct PluginLinkErrorPayload: Equatable, Sendable, Codable {
    public let code: PluginLinkErrorCode
    public let message: String

    public init(code: PluginLinkErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

/// The error catalog is closed: a new code is a protocol increment; change the spec first, then the implementation.
public enum PluginLinkErrorCode: String, Equatable, Sendable, Codable {
    /// hello token validation failed.
    case unauthorized
    /// protocolVersion is not supported by the host.
    case unsupportedVersion
    /// The message is not valid PluginLink JSON (unknown op, missing field, non-text frame).
    case invalidMessage
}
