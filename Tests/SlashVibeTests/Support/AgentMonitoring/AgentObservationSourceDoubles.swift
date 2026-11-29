import Foundation
import SlashVibeDomain

/// A hand-driven observation source: tests push batches into the stream, and `finish()` simulates the source end.
/// Shared by the coordinator-lifecycle and probe-batch-publish suites.
final class BufferedObservationSource: AgentObservationSource, @unchecked Sendable {
    let batches: AsyncStream<[AgentObservation]>
    private let continuation: AsyncStream<[AgentObservation]>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: [AgentObservation].self)
        batches = stream
        self.continuation = continuation
    }

    func emit(_ batch: [AgentObservation]) {
        continuation.yield(batch)
    }

    func finish() {
        continuation.finish()
    }
}
