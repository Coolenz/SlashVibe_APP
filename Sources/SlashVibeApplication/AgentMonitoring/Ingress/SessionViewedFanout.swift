import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Read-signal outlet (design/read-layer.md "Unified read layer"): fan-in the viewing edges of each
/// provider's `SessionViewedSource`, fan-out to all consumers (the CDC
/// device link, the Island debug synthesizer). Stateless, zero synthesis — establishing and
/// clearing unread is managed by each consumer itself; this outlet only carries the one-shot signal "this session has been viewed by the user".
///
/// **Best-effort contract**: no caching, no replay, no compensation for loss on disconnect;
/// consequence of loss = the consumer's unread stays lit, healing on the next signal or its own interaction. A consumer handles it
/// by its own semantics on receipt, and idempotently ignores unknown sessions.
public actor SessionViewedFanout: MonitoringLifecycle {

    private let viewedSources: [any SessionViewedSource]

    private var isStarted = false
    private var isStopped = false
    private var tasks: [Task<Void, Never>] = []

    private var continuations: [UUID: AsyncStream<SessionViewedEvent>.Continuation] = [:]

    public init(viewedSources: [any SessionViewedSource]) {
        self.viewedSources = viewedSources
    }

    /// Subscribe to all input sources (design/mechanisms.md "Startup, pause and exit": consumers before producers — the viewed stream buffers
    /// `bufferingNewest(64)`, so a late subscription loses events). Idempotent; cannot be reactivated after the terminal state.
    public func activate() async {
        guard !isStarted, !isStopped else { return }
        isStarted = true
        for source in viewedSources {
            tasks.append(Task { [weak self, source] in
                for await event in source.viewed {
                    guard let self else { return }
                    await self.ingestViewed(event)
                }
            })
        }
    }

    /// Gate disabled: no phases — the viewing sources during the gate period (IPC subscription / GUI warehouse owner) stop producing on their own,
    /// and this outlet stays subscribed until the producer streams terminate. A source's single stream is a one-shot subscription surface and
    /// cannot be re-attached after cancellation (Infrastructure AGENTS "AsyncStream single-consumer semantics").
    public func deactivate() async {}

    /// Process exit path: cancel subscriptions and end the outward stream. Irreversible.
    public func shutdown() async {
        guard !isStopped else { return }
        isStopped = true
        isStarted = false
        for task in tasks { task.cancel() }
        tasks = []
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations = [:]
    }

    /// Create a new read-signal subscription stream (an event stream; the buffer size is aligned with the source's `bufferingNewest(64)`).
    /// After termination, a subscription ends immediately and delivers nothing.
    public func makeViewedStream() -> AsyncStream<SessionViewedEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            guard !isStopped else {
                continuation.finish()
                return
            }
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    public func ingestViewed(_ event: SessionViewedEvent) {
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }
}
