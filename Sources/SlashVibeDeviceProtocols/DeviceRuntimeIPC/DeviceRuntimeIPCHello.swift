import Foundation

/// First handshake packet; on a version mismatch the child process replies with an `unsupportedVersion` error and closes the connection.
public struct DeviceRuntimeIPCHello: Equatable, Sendable, Codable {
    public static let protocolVersion = 1

    public let protocolVersion: Int
    public let client: String

    public init(protocolVersion: Int = DeviceRuntimeIPCHello.protocolVersion, client: String) {
        self.protocolVersion = protocolVersion
        self.client = client
    }
}

public struct DeviceRuntimeIPCHelloAck: Equatable, Sendable, Codable {
    public let protocolVersion: Int
    public let capabilities: DeviceRuntimeIPCCapabilities

    public init(
        protocolVersion: Int = DeviceRuntimeIPCHello.protocolVersion,
        capabilities: DeviceRuntimeIPCCapabilities
    ) {
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
    }
}
