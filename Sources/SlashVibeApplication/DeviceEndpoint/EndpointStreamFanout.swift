import Foundation

/// Fans one stream out to multiple subscribers. The device endpoint's connection state and upstream events are handed over through it: the coordinator re-subscribes on every start.
/// With `retainsLatest`, a new subscriber first receives the latest item, with the same semantics as the device runtime IPC's connection state stream.
public final class EndpointStreamFanout<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let retainsLatest: Bool
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]
    private var latest: Element?

    public init(retainsLatest: Bool = false) {
        self.retainsLatest = retainsLatest
    }

    public func subscribe(
        _ policy: AsyncStream<Element>.Continuation.BufferingPolicy
    ) -> AsyncStream<Element> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: policy) { continuation in
            let replay = lock.withLock { () -> Element? in
                continuations[id] = continuation
                return retainsLatest ? latest : nil
            }
            if let replay { continuation.yield(replay) }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { self.continuations.removeValue(forKey: id) }
            }
        }
    }

    public func yield(_ element: Element) {
        let targets = lock.withLock { () -> [AsyncStream<Element>.Continuation] in
            if retainsLatest { latest = element }
            return Array(continuations.values)
        }
        for continuation in targets {
            continuation.yield(element)
        }
    }
}
