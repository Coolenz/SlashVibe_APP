import Foundation
import SlashVibeDeviceProtocols
import OSLog

final class CDCWriteCancellation: @unchecked Sendable {
    let stopsAtFrameBoundary: Bool
    private let lock = NSLock()
    private var cancelled = false
    private var action: (@Sendable () -> Void)?

    init(stopsAtFrameBoundary: Bool = false) {
        self.stopsAtFrameBoundary = stopsAtFrameBoundary
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        let callback = lock.withLock { () -> (@Sendable () -> Void)? in
            guard !cancelled else { return nil }
            cancelled = true
            return action
        }
        callback?()
    }

    func install(_ action: @escaping @Sendable () -> Void) {
        let run = lock.withLock { () -> Bool in
            self.action = action
            return cancelled
        }
        if run { action() }
    }
}
