import Foundation
import SlashVibeDomain

/// The jump requests the outside world receives, in call order.
final class RecordingJumpExecutor: JumpAnchorExecutionPort, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [JumpAnchor] = []

    var opened: [JumpAnchor] { lock.withLock { stored } }

    func open(_ anchor: JumpAnchor) async throws(JumpAnchorExecutionError) {
        lock.withLock { stored.append(anchor) }
    }
}
