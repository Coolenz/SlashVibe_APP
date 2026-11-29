import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

final class CDCFirmwareMaintenanceSession: FirmwareMaintenanceSession, @unchecked Sendable {
    let events: AsyncStream<FirmwareMaintenanceSessionEvent>

    private let sendRequestOperation: @Sendable (USBMaintenanceRequest) async throws -> Void
    private let sendDebugCommandOperation: @Sendable (String) async throws -> Void
    private let releaseOperation: @Sendable () async -> Void
    private let lock = NSLock()
    private var released = false

    init(
        events: AsyncStream<FirmwareMaintenanceSessionEvent>,
        sendRequest: @escaping @Sendable (USBMaintenanceRequest) async throws -> Void,
        sendDebugCommand: @escaping @Sendable (String) async throws -> Void,
        release: @escaping @Sendable () async -> Void
    ) {
        self.events = events
        sendRequestOperation = sendRequest
        sendDebugCommandOperation = sendDebugCommand
        releaseOperation = release
    }

    func send(_ request: USBMaintenanceRequest) async throws {
        guard lock.withLock({ !released }) else {
            throw CDCTransportError.maintenanceSessionReleased
        }
        try await sendRequestOperation(request)
    }

    func send(debugCommand: String) async throws {
        guard lock.withLock({ !released }) else {
            throw CDCTransportError.maintenanceSessionReleased
        }
        try await sendDebugCommandOperation(debugCommand)
    }

    func release() async {
        let shouldRelease = lock.withLock { () -> Bool in
            guard !released else { return false }
            released = true
            return true
        }
        guard shouldRelease else { return }
        await releaseOperation()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
