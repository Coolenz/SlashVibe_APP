import Foundation

public enum DeviceRuntimeIPCErrorCode: String, Sendable, Codable, Equatable {
    case timeout
    case connClosed
    case capacityExceeded
    case unsupportedVersion
    case unknownOp
    case invalidPayload
    case notReady
    case domainError
}

/// IPC-layer errors. `domainTag` carries the case name of the forwarded Domain error,
/// and the tag ↔ Domain error mapping table is held by the glue on each side.
/// Doubles as an error value that both sides can throw directly (the failure surface of the host handler for reverse requests).
public struct DeviceRuntimeIPCError: Error, Equatable, Sendable, Codable {
    public let code: DeviceRuntimeIPCErrorCode
    public let domainTag: String?
    public let detail: String?

    public init(
        code: DeviceRuntimeIPCErrorCode,
        domainTag: String? = nil,
        detail: String? = nil
    ) {
        self.code = code
        self.domainTag = domainTag
        self.detail = detail
    }
}
