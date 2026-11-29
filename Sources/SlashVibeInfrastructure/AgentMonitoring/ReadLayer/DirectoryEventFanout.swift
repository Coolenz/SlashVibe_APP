import Foundation
import SlashVibeDeviceProtocols

/// AsyncStream fan-out of directory event batches (subscription registration / fan-out delivery / termination removal). The lock is
/// borrowed from the holder: the subscriber table shares the same lock with the business state of `DirectoryEventWatcher`, so subscription and
/// fan-out delivery naturally share the same critical section. `*Locked` methods require the caller to enter holding the lock.
///
/// Removal is executed asynchronously via `onTermination` into a `Task`: the lock-holding chain of `finishAllLocked()` would
/// call `onTermination` back synchronously, and re-acquiring the borrowed lock on the same thread would self-deadlock; a late asynchronous removal against an already cleared
/// table is an idempotent no-op. The buffering policy must be explicitly bounded: `AsyncStream { }` defaults to `.unbounded`,
/// and a zombie subscriber (holding the stream without iterating) would make the producer buffer without limit.
final class DirectoryEventFanout: @unchecked Sendable {

    private let lock: NSLock
    private var subscribers: [UUID: AsyncStream<[URL]>.Continuation] = [:]

    init(lock: NSLock) {
        self.lock = lock
    }

    /// Create an independent new subscription stream and register it (the caller holds the lock). Events are transient signals, with no snapshot replay.
    func subscribeLocked(
        bufferingPolicy: AsyncStream<[URL]>.Continuation.BufferingPolicy
    ) -> AsyncStream<[URL]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: [URL].self,
            bufferingPolicy: bufferingPolicy
        )
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in self?.removeSubscriber(id) }
        }
        return stream
    }

    /// Subscription reply after the terminal state: an immediately terminated stream (not registered — a late subscriber must not get a
    /// live stream that never ends).
    func finishedStream(
        bufferingPolicy: AsyncStream<[URL]>.Continuation.BufferingPolicy
    ) -> AsyncStream<[URL]> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: [URL].self,
            bufferingPolicy: bufferingPolicy
        )
        continuation.finish()
        return stream
    }

    /// Fan-out delivery (the caller holds the lock): cancelled subscribers are removed in place (idempotent
    /// if `onTermination` is late).
    func publishLocked(_ urls: [URL]) {
        var terminated: [UUID] = []
        for (id, continuation) in subscribers {
            if case .terminated = continuation.yield(urls) {
                terminated.append(id)
            }
        }
        for id in terminated {
            subscribers[id] = nil
        }
    }

    /// Terminate all subscription streams (the caller holds the lock). Clear the table first, then finish: the asynchronous
    /// removal of onTermination may run concurrently with this traversal.
    func finishAllLocked() {
        let doomed = Array(subscribers.values)
        subscribers.removeAll()
        for continuation in doomed {
            continuation.finish()
        }
    }

    private func removeSubscriber(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        subscribers[id] = nil
    }
}
