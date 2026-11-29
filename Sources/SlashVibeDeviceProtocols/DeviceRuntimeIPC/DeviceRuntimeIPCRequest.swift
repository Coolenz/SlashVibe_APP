import Foundation

/// Request envelope of the control channel. `args` is the raw JSON object bytes (a Domain Codable product),
/// and the schema authority is on the Domain type side; this layer is unaware of fields.
public struct DeviceRuntimeIPCRequest: Equatable, Sendable, Codable {
    public let id: UUID
    public let op: String
    public let args: Data?

    public init(id: UUID, op: String, args: Data? = nil) {
        self.id = id
        self.op = op
        self.args = args
    }
}
