public struct DisplayProjectionEnvelope: Sendable, Equatable {
    public let target: LogicalEndpointID
    public let bindingGeneration: EndpointBindingGeneration
    public let snapshot: DisplaySnapshot

    public init(
        target: LogicalEndpointID,
        bindingGeneration: EndpointBindingGeneration,
        snapshot: DisplaySnapshot
    ) {
        self.target = target
        self.bindingGeneration = bindingGeneration
        self.snapshot = snapshot
    }
}

/// The synchronous result of `publish`; it only says whether this snapshot was handed to the link, and whether the device commits it is announced separately by `DisplayProjectionCommit`.
public enum DisplayProjectionReceipt: Sendable, Equatable, Codable {
    /// Written out, or queued behind the in-flight snapshot as the latest pending content.
    case submitted
    /// No content to send: it matches the state the device has confirmed, or it is the one the device has already rejected.
    case unchanged
    /// The binding has changed generation, and this snapshot does not belong to the current session.
    case superseded
    /// Cannot be encoded, for example the display mode is not dashboard, or the task count exceeds device capacity.
    case rejected
    /// There is currently no usable device binding.
    case unavailable
    /// The current endpoint has no screen to refresh: builds hosting a simulated device do not include the firmware rendering library. The endpoint itself is usable and is not a link fault.
    case screenUnavailable
}

/// The device's commit result for an already-sent snapshot. `sequence` is `DisplaySnapshot.sequence`.
public enum DisplayProjectionCommit: Sendable, Equatable {
    case applied(sequence: UInt64, snapshot: DisplaySnapshot)
    case rejected(sequence: UInt64, reason: UInt8)
}

public protocol DisplayProjectionPort: Sendable {
    func publish(_ envelope: DisplayProjectionEnvelope) async -> DisplayProjectionReceipt

    /// Gives results in the order the device confirmed them.
    var commits: AsyncStream<DisplayProjectionCommit> { get }
}
