import Foundation
import SlashVibeDomain

/// Runtime implementation of `CompletionNotifier`.
///
/// Projects the coordinator's completion card upsert/remove into a `CompletionEvent` notification stream
/// for subscribers to consume (diagnostic logs, unread synthesis, etc.). This implementation holds no business source of truth — the truth is in
/// `AgentPresenceIndex`; here it only forwards "notifications". Multiple subscribers each call
/// `makeEventsStream()` and do not preempt each other (same structure as the coordinator's snapshot fan-out);
/// a notification is a transient event, not state, and new subscribers get no history replay.
public actor CompletionNotificationAdapter: CompletionNotifier {

    public enum CompletionEvent: Sendable, Equatable {
        case upsert(AgentPresence)
        case remove(TurnID)
    }

    private var continuations: [UUID: AsyncStream<CompletionEvent>.Continuation] = [:]

    public init() {}

    /// Create a new event subscription stream. Each call returns an independent stream that can be consumed in parallel.
    public func makeEventsStream() -> AsyncStream<CompletionEvent> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1024)) { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    public func upsert(presence: AgentPresence) async {
        let event = CompletionEvent.upsert(presence)
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    public func remove(turnID: TurnID) async {
        let event = CompletionEvent.remove(turnID)
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }
}
