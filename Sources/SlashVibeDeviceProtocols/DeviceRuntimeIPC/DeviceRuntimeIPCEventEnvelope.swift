import Foundation

/// Stream event envelope of the events channel. A non-nil `dropped` greater than 0 is a server overflow gap marker,
/// and the client must expose the count to the consumer and must not silently reset it to zero.
public struct DeviceRuntimeIPCEventEnvelope: Equatable, Sendable, Codable {
    public let stream: String
    public let payload: Data?
    public let dropped: UInt64?

    public init(stream: String, payload: Data? = nil, dropped: UInt64? = nil) {
        self.stream = stream
        self.payload = payload
        self.dropped = dropped
    }
}
