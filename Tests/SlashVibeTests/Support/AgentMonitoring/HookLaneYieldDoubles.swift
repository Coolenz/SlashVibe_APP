import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain

/// Shared doubles for hook lane yield tests.
///
/// In contrast to `HookTransportSpy` (empty stream): frames are delivered actively by the test (simulating a relay connecting and sending frames),
/// `closeConnection` (yield = close the connection without writing a response) and `sendResponse` (normal writeback) are observable.

/// Hook transport that can send frames.
actor HookTransportProbe: HookFrameSource {
    nonisolated let frames: AsyncStream<(HookTransportConnectionID, HookIngestFrame)>
    nonisolated let connectionLost: AsyncStream<HookTransportConnectionID>

    private let framesContinuation: AsyncStream<(HookTransportConnectionID, HookIngestFrame)>.Continuation
    private var closedConnections: [HookTransportConnectionID] = []
    private var writtenResponses: [Data] = []
    private var holdsResponses = false
    private var responseContinuation: CheckedContinuation<Void, Never>?

    init() {
        let (frames, continuation) = AsyncStream<(HookTransportConnectionID, HookIngestFrame)>.makeStream()
        self.frames = frames
        self.framesContinuation = continuation
        let (lost, _) = AsyncStream.makeStream(of: HookTransportConnectionID.self)
        self.connectionLost = lost
    }

    /// Simulates hook frames arriving after one relay connection.
    nonisolated func emit(_ frame: HookIngestFrame, on connectionID: HookTransportConnectionID) {
        framesContinuation.yield((connectionID, frame))
    }

    /// Connections closed by the app side (yield / drain wrap-up), in order of occurrence.
    var closed: [HookTransportConnectionID] {
        closedConnections
    }

    /// Response bytes written out via `sendResponse` (normal approval writeback path).
    var responses: [Data] {
        writtenResponses
    }

    func sendResponse(_ data: Data, on connectionID: HookTransportConnectionID) async -> Bool {
        writtenResponses.append(data)
        if holdsResponses {
            await withCheckedContinuation { responseContinuation = $0 }
        }
        return true
    }

    func holdResponses() { holdsResponses = true }

    func releaseResponse() {
        holdsResponses = false
        responseContinuation?.resume()
        responseContinuation = nil
    }

    func closeConnection(_ connectionID: HookTransportConnectionID) async {
        closedConnections.append(connectionID)
    }
}

/// Collection box for hook lane yield events (a test observation point across actor boundaries).
final class HookLaneYieldEventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [HookLaneYieldEvent] = []

    var all: [HookLaneYieldEvent] {
        lock.lock(); defer { lock.unlock() }
        return events
    }

    func append(_ event: HookLaneYieldEvent) {
        lock.lock(); defer { lock.unlock() }
        events.append(event)
    }
}
