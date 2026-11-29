import Foundation

/// Response envelope of the control channel; `result` is raw JSON bytes, with the same semantics as `DeviceRuntimeIPCRequest.args`.
public struct DeviceRuntimeIPCResponse: Equatable, Sendable, Codable {
    public let id: UUID
    public let ok: Bool
    public let result: Data?
    public let error: DeviceRuntimeIPCError?

    public init(id: UUID, ok: Bool, result: Data? = nil, error: DeviceRuntimeIPCError? = nil) {
        self.id = id
        self.ok = ok
        self.result = result
        self.error = error
    }

    public static func success(id: UUID, result: Data? = nil) -> DeviceRuntimeIPCResponse {
        DeviceRuntimeIPCResponse(id: id, ok: true, result: result)
    }

    public static func failure(id: UUID, error: DeviceRuntimeIPCError) -> DeviceRuntimeIPCResponse {
        DeviceRuntimeIPCResponse(id: id, ok: false, error: error)
    }
}
