import Dispatch
import Foundation
import SlashVibeDeviceProtocols
import Network
import SlashVibeDomain

/// Resident NWPathMonitor adapter: starts on creation, caches the latest path verdict, and queries read the cache.
/// `requiresConnection` (the user must connect first, e.g. captive Wi-Fi) is treated as unavailable —
/// a recording is bound to fail to send in this state, so it is a class-A pre-check block, same as `unsatisfied`.
public final class NetworkPathMonitorStatusSource: NetworkInterfaceStatusSource, @unchecked Sendable {
    private let lock = NSLock()
    private let monitor = NWPathMonitor()
    private var latestStatus: NetworkInterfaceStatus?

    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let status: NetworkInterfaceStatus = path.status == .satisfied ? .satisfied : .unsatisfied
            self.lock.lock()
            self.latestStatus = status
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "com.slashvibe.desktop.network-path"))
    }

    public func currentStatus() async throws -> NetworkInterfaceStatus {
        guard let status = cachedStatus() else { throw NetworkInterfaceStatusError.notReady }
        return status
    }

    private func cachedStatus() -> NetworkInterfaceStatus? {
        lock.lock()
        defer { lock.unlock() }
        return latestStatus
    }

    deinit {
        monitor.cancel()
    }
}
