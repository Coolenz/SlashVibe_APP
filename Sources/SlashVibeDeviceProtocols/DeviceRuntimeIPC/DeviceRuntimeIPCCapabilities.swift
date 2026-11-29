import Foundation

/// Snapshot of port capability-class attributes. Sent initially via `helloAck` and resent on `capabilities` stream changes;
/// there is no polling op, and the client always holds the latest snapshot.
public struct DeviceRuntimeIPCCapabilities: Equatable, Sendable, Codable {
    public var supportsFragmentation: Bool
    public var supportsBidirectionalEvents: Bool
    public var hasCurrentProjectionBinding: Bool

    public init(
        supportsFragmentation: Bool,
        supportsBidirectionalEvents: Bool,
        hasCurrentProjectionBinding: Bool
    ) {
        self.supportsFragmentation = supportsFragmentation
        self.supportsBidirectionalEvents = supportsBidirectionalEvents
        self.hasCurrentProjectionBinding = hasCurrentProjectionBinding
    }
}
