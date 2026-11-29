import Foundation
import SlashVibeDeviceProtocols

/// Capture byte metering: the audio pump writes in a separate task, failure attribution reads on the main actor; a lock protects cross-task access.
/// 0 bytes throughout = input source missing (e.g. headphones not plugged in), used to attribute failure prompts to the microphone.
final class AudioCaptureMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = 0

    func add(_ count: Int) {
        guard count > 0 else { return }
        lock.lock()
        bytes += count
        lock.unlock()
    }

    var totalBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return bytes
    }
}
