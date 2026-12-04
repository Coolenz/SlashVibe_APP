import Foundation

/// Domain port of `HookTransport`: Application depends only on this protocol, not on a concrete infra transport.
///
/// The concrete implementation (`HookTransport`) is created and injected by `SlashVibeApp/Composition`;
/// frames / connectionLost are one-way streams, and sendResponse / closeConnection are the writeback primitives.
public protocol HookFrameSource: Sendable {
    /// Each frame = one hook event parsed from a connection. Frames on the same connection are delivered in order.
    var frames: AsyncStream<(HookTransportConnectionID, HookIngestFrame)> { get }
    /// Connection-disconnect event, notified by connection ID. The disconnect comes after all frames of that connection.
    var connectionLost: AsyncStream<HookTransportConnectionID> { get }
    /// Write back response bytes. Returns false on failure, to be mapped to a domain error by the caller.
    func sendResponse(_ data: Data, on connectionID: HookTransportConnectionID) async -> Bool
    /// Close and release the connection (idempotent).
    func closeConnection(_ connectionID: HookTransportConnectionID) async
}
