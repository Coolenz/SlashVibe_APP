import Foundation
import SlashVibeDeviceProtocols
import OSLog

protocol CDCCallbackWriter: CDCConnection {
    @discardableResult
    func enqueueWrite(
        _ data: Data,
        validation: @escaping @Sendable () -> Bool,
        completion: @escaping @Sendable (Result<Void, Error>) -> Void
    ) -> CDCWriteCancellation
}
