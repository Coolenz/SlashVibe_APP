import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Fan-out of event streams: no replay, each subscriber buffers separately.
final class CDCEventFanout<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let fanout: StreamFanout<Value>
    private let bufferingPolicy: AsyncStream<Value>.Continuation.BufferingPolicy

    init(bufferingPolicy: AsyncStream<Value>.Continuation.BufferingPolicy) {
        self.bufferingPolicy = bufferingPolicy
        self.fanout = StreamFanout(lock: lock)
    }

    func makeStream() -> AsyncStream<Value> {
        lock.lock()
        defer { lock.unlock() }
        return fanout.subscribeLocked(replay: [], bufferingPolicy: bufferingPolicy)
    }

    func publish(_ value: Value) {
        lock.lock()
        defer { lock.unlock() }
        fanout.publishLocked(value)
    }

    deinit {
        lock.lock()
        defer { lock.unlock() }
        fanout.finishAllLocked()
    }
}
