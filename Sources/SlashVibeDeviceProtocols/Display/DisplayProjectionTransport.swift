import Foundation

/// The device's result for a snapshot that was sent, carrying the generation of the binding it belongs to.
public struct DisplaySnapshotResult: Sendable, Equatable, Codable {
    public let result: USBSnapshotResult
    public let bindingGeneration: EndpointBindingGeneration

    public init(result: USBSnapshotResult, bindingGeneration: EndpointBindingGeneration) {
        self.result = result
        self.bindingGeneration = bindingGeneration
    }
}

/// Narrow port used by the projection adapter.
///
/// The port exposes only binding validation, sending of encoded chunks and snapshot results, and does not expose the serial port, reconnection, settings, audio
/// or maintenance sessions. The physical owner is held by the runtime-side `CDCTransport`; after process isolation
/// the main process implements the same port as an IPC client.
public protocol DisplayProjectionTransport: Sendable {
    var hasCurrentProjectionBinding: Bool { get }

    func currentProjectionContext(
        expectedGeneration: EndpointBindingGeneration
    ) -> CDCProjectionContext?

    /// Write a snapshot's chunks to the link in order. On return the chunks have been fully written, and the commit result arrives via `snapshotResults`.
    func publishProjection(
        _ frames: [ScreenPacketFrame],
        context: CDCProjectionContext
    ) async -> DisplayProjectionReceipt

    var snapshotResults: AsyncStream<DisplaySnapshotResult> { get }
}
