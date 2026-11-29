import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

final class CDCConnectionStateFanout: @unchecked Sendable {
    private let lock = NSLock()
    private let fanout: StreamFanout<ScreenConnectionState>
    private var latest = ScreenConnectionState.disconnected

    init() {
        self.fanout = StreamFanout(lock: lock)
    }

    /// Subscribe to the connection state stream: each call returns a new independent stream, and subscribing replays the current state (a state stream —
    /// subscribers only want the latest value, buffered with `.bufferingNewest(1)`).
    func makeStream() -> AsyncStream<ScreenConnectionState> {
        lock.lock()
        defer { lock.unlock() }
        return fanout.subscribeLocked(replay: [latest], bufferingPolicy: .bufferingNewest(1))
    }

    func publish(_ state: ScreenConnectionState) {
        lock.lock()
        defer { lock.unlock() }
        latest = state
        fanout.publishLocked(state)
    }

    deinit {
        lock.lock()
        defer { lock.unlock() }
        fanout.finishAllLocked()
    }
}
