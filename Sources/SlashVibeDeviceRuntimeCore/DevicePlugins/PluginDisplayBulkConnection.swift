import Foundation

/// Exit of the vendor bulk channel for full-screen images: write repeatedly after open; close releases the interface.
/// The lifecycle follows the plugin display session; each session uses a new connection instance, and an instance is dead after close.
/// The implementation guarantees write and close run serially, with close queued after in-flight writes: session teardown relies on it
/// to wait for in-flight writes to finish before the device switches back to the dashboard page.
public protocol PluginDisplayBulkConnection: Sendable {
    func open() async throws
    func write(_ data: Data) async throws
    func close() async
}

public enum PluginDisplayBulkError: Error, Equatable, Sendable {
    /// No vendor interface matching the VID/PID/interface number was enumerated (device not plugged in, or the firmware's USB descriptors do not include it).
    case deviceNotFound
    case interfaceOpenFailed(Int32)
    /// The interface is open but has no expected bulk OUT pipe.
    case bulkOutPipeNotFound
    case writeFailed(Int32)
    case notOpen
    case closed
}
