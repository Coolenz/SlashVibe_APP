import Foundation
import SlashVibeDeviceProtocols

/// The sole implementation of the AsyncStream fan-out machinery (subscription registration / snapshot replay / fan-out delivery / termination removal),
/// shared by **synchronous-family** fan-out owners: components whose entry points are in synchronous callbacks or inside someone else's critical section
/// (CDC transport channel, FSEvents wrappers, and the like) and cannot be turned into actors. Fan-out owners whose entry points are Task / tick /
/// stream consumption (manifest sources and the like) follow the actor pattern, where isolation itself carries the discipline, and do not go through
/// this type. Stream shape rules have a single source: this module's `AGENTS.md` "AsyncStream single-consumer semantics".
///
/// The lock is borrowed from the holder: the subscriber table shares one lock with the caller's business state, so subscription replay and fan-out
/// delivery are naturally in the same critical section. The admission termination flag has its own short lock; the termination callback releases it before scheduling removal,
/// and does not synchronously acquire the owner lock in reverse. `*Locked` methods require the caller to enter holding the lock; the borrowed lock is only acquired
/// by the asynchronous removal path itself (see below).
///
/// Deadlock discipline (converged inside this type, invisible to callers):
/// - `finish()` **synchronously** calls back `onTermination` on the calling thread. The removal action is handed to a
///   `Task` to run asynchronously and does not re-take the lock, so `finishAllLocked()` can be
///   called safely from a lock-holding path; a late asynchronous removal is an idempotent no-op on an already-cleared table.
/// - `publishLocked` yields while holding the lock: yield does not synchronously call back any code (buffering follows the subscription
///   policy, and a slow subscriber does not block the producer), and cancelled subscribers are removed
///   in place by the `.terminated` return value.
public final class StreamFanout<Element: Sendable>: @unchecked Sendable {

    private final class TerminationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var terminated = false

        var isTerminated: Bool { lock.withLock { terminated } }
        func markTerminated() { lock.withLock { terminated = true } }
    }

    private let lock: NSLock
    /// Subscriber table (protected by the borrowed lock): one independent stream per consumer.
    private var subscribers: [UUID: AsyncStream<Element>.Continuation] = [:]
    private var admissionOwner: UUID?
    private var admissionOwnerTermination: TerminationFlag?

    public init(lock: NSLock) {
        self.lock = lock
    }

    /// Subscribe: create an independent stream, replay snapshot elements, register (the caller holds the lock — the replay content is read from the caller's
    /// critical section and does not interleave with later fan-out delivery). Event-type streams have no replay; pass an empty array. Subscriptions after the terminal
    /// state use `finishedStream(bufferingPolicy:)`.
    ///
    /// `bufferingPolicy` is mandatory: `AsyncStream { }` defaults to `.unbounded`, and a zombie subscriber
    /// (holding the stream without iterating) would make the producer buffer without limit.
    public func subscribeLocked(
        replay: [Element],
        bufferingPolicy: AsyncStream<Element>.Continuation.BufferingPolicy,
        admissionCapacity: Int? = nil
    ) -> AsyncStream<Element> {
        // When cancellation has completed but the asynchronous removal has not yet run, a new subscription must still take over admission; the flag does not borrow the owner lock.
        if admissionOwnerTermination?.isTerminated == true {
            if let admissionOwner { subscribers[admissionOwner] = nil }
            admissionOwner = nil
            admissionOwnerTermination = nil
        }
        let id = UUID()
        let ownsAdmission = admissionCapacity != nil && admissionOwner == nil
        let termination = ownsAdmission ? TerminationFlag() : nil
        let (stream, continuation) = AsyncStream.makeStream(
            of: Element.self,
            bufferingPolicy: ownsAdmission ? .bufferingOldest(max(1, admissionCapacity!)) : bufferingPolicy
        )
        for element in replay {
            continuation.yield(element)
        }
        subscribers[id] = continuation
        if ownsAdmission {
            admissionOwner = id
            admissionOwnerTermination = termination
        }
        continuation.onTermination = { [weak self] _ in
            termination?.markTerminated()
            // Asynchronous removal: the lock-holding path of finish() calls back here synchronously, and re-taking the borrowed lock on the same thread
            // would self-deadlock; hand it to a Task, idempotent when late.
            Task { [weak self] in self?.removeSubscriber(id) }
        }
        return stream
    }

    /// Reply to a subscription after the terminal state: a stream that finishes immediately (not registered — a late subscriber must not get
    /// a live stream that never ends).
    public func finishedStream(
        bufferingPolicy: AsyncStream<Element>.Continuation.BufferingPolicy
    ) -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: Element.self,
            bufferingPolicy: bufferingPolicy
        )
        continuation.finish()
        return stream
    }

    /// Fan-out delivery (the caller holds the lock): cancelled subscribers are removed in place (idempotent
    /// when `onTermination` is late).
    public func publishLocked(_ element: Element) {
        var terminated: [UUID] = []
        for (id, continuation) in subscribers {
            if case .terminated = continuation.yield(element) {
                terminated.append(id)
            }
        }
        for id in terminated {
            subscribers[id] = nil
            if admissionOwner == id {
                admissionOwner = nil
                admissionOwnerTermination = nil
            }
        }
    }

    /// A reliable event is first handed to the main consumer stream; observer subscribers are notified only after it completes bounded admission.
    public func publishAdmittedLocked(_ element: Element) -> Bool {
        guard let owner = admissionOwner, let continuation = subscribers[owner] else { return false }
        switch continuation.yield(element) {
        case .enqueued:
            var terminated: [UUID] = []
            for (id, observer) in subscribers where id != owner {
                if case .terminated = observer.yield(element) { terminated.append(id) }
            }
            for id in terminated { subscribers[id] = nil }
            return true
        case .dropped:
            return false
        case .terminated:
            subscribers[owner] = nil
            admissionOwner = nil
            admissionOwnerTermination = nil
            return false
        @unknown default:
            return false
        }
    }

    /// Terminate all subscription streams (the caller holds the lock). Clear the table first, then finish: the asynchronous removal of onTermination
    /// may run concurrently with this traversal.
    public func finishAllLocked() {
        let doomed = Array(subscribers.values)
        subscribers.removeAll()
        admissionOwner = nil
        admissionOwnerTermination = nil
        for continuation in doomed {
            continuation.finish()
        }
    }

    /// Current number of subscribers (the caller holds the lock).
    public var countLocked: Int {
        subscribers.count
    }

    private func removeSubscriber(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        subscribers[id] = nil
        if admissionOwner == id {
            admissionOwner = nil
            admissionOwnerTermination = nil
        }
    }
}
