import Foundation
import SlashVibeDeviceProtocols

/// Active count of in-process background synchronous work.
///
/// When the cooperative thread pool is pinned by long synchronous tasks, the "presence" of those tasks must be carried into link logs;
/// otherwise we can only prove the pool is starved, not who starved it. Only the count is recorded here, not file paths.
public enum BackgroundWorkGauge {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var activeCatchUps = 0
        var activeBlockingReads = 0
        var blockingReadStartedAt: [UInt64] = []
    }

    private static let storage = Storage()

    public static func beginCatchUp() {
        storage.lock.lock()
        storage.activeCatchUps += 1
        storage.lock.unlock()
    }

    public static func endCatchUp() {
        storage.lock.lock()
        if storage.activeCatchUps > 0 { storage.activeCatchUps -= 1 }
        storage.lock.unlock()
    }

    public static func beginBlockingRead(at uptimeNanoseconds: UInt64) {
        storage.lock.lock()
        storage.activeBlockingReads += 1
        storage.blockingReadStartedAt.append(uptimeNanoseconds)
        storage.lock.unlock()
    }

    public static func endBlockingRead(at uptimeNanoseconds: UInt64) {
        storage.lock.lock()
        if storage.activeBlockingReads > 0 { storage.activeBlockingReads -= 1 }
        if let index = storage.blockingReadStartedAt.firstIndex(where: { $0 <= uptimeNanoseconds }) {
            storage.blockingReadStartedAt.remove(at: index)
        }
        storage.lock.unlock()
    }

    public static var catchUpCount: Int {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.activeCatchUps
    }

    public static var blockingReadCount: Int {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.activeBlockingReads
    }

    public static var longestBlockingReadMilliseconds: UInt64 {
        let now = DispatchTime.now().uptimeNanoseconds
        storage.lock.lock()
        defer { storage.lock.unlock() }
        guard let oldest = storage.blockingReadStartedAt.min(), now >= oldest else { return 0 }
        return (now - oldest) / 1_000_000
    }
}
