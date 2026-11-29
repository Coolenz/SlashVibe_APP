import Foundation

/// Handshake first packet. Token authentication completes inside hello and does not go through the URL query string or HTTP headers — any
/// WebSocket client on all three sides can connect with zero configuration (ADR 0007 decision 1).
/// On a version mismatch the host replies with an `unsupportedVersion` error and closes the connection.
/// Contract: docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md "Connection and handshake".
public struct PluginLinkHello: Equatable, Sendable, Codable {
    public static let protocolVersion = 1

    public let protocolVersion: Int
    public let token: String

    public init(protocolVersion: Int = PluginLinkHello.protocolVersion, token: String) {
        self.protocolVersion = protocolVersion
        self.token = token
    }
}

public struct PluginLinkHelloAck: Equatable, Sendable, Codable {
    /// Current values of the closed set of capabilities: pixel frame channel, input event channel, audio channel, and speaker channel.
    public static let capabilityDisplay = "display"
    public static let capabilityInput = "input"
    public static let capabilityMic = "mic"
    /// Speaker channel (binary op `0x03`).
    public static let capabilitySpeaker = "speaker"
    /// In-App page channel (`pagePost` / `pageMessage` / `badge` / `languageChanged`).
    public static let capabilityPage = "page"
    /// Component-tree device UI (`displayView`).
    public static let capabilityView = "view"

    public let protocolVersion: Int
    /// Closed set of host capabilities; unknown values are ignored, and a missing field decodes to an empty set.
    public let capabilities: [String]

    public init(protocolVersion: Int = PluginLinkHello.protocolVersion, capabilities: [String] = []) {
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion
        case capabilities
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
        capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities) ?? []
    }
}
