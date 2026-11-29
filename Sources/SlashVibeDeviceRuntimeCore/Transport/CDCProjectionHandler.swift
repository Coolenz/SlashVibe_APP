import Foundation
import OSLog
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Writes the fragments of a snapshot to the link in order and returns once written. The device's commit result is delivered by the transport layer
/// to the publisher through `snapshotResults`; this does not wait or retry.
final class CDCProjectionHandler: @unchecked Sendable {
    typealias Pause = @Sendable () async -> Void

    private static let logger = Logger(subsystem: "com.slashvibe.desktop", category: "screenTransport")
    private static let framesPerPause = 4
    private static let pauseDuration = Duration.milliseconds(1)

    /// Count for yielding between fragments: after every few fragments, pause to give control traffic on the same serial writer a chance.
    private final class PauseCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var remaining = CDCProjectionHandler.framesPerPause

        func nextDelay() -> Duration {
            lock.lock()
            defer { lock.unlock() }
            remaining -= 1
            guard remaining == 0 else { return .zero }
            remaining = CDCProjectionHandler.framesPerPause
            return CDCProjectionHandler.pauseDuration
        }
    }

    func publish(
        _ frames: [ScreenPacketFrame],
        context: CDCProjectionContext,
        gateway: CDCRuntimeGateway,
        beforeTransmission: Pause? = nil
    ) async -> DisplayProjectionReceipt {
        guard let sequence = frames.first?.sequence,
              frames.allSatisfy({ $0.kind == .displaySnapshotFrame && $0.sequence == sequence }) else {
            return .rejected
        }
        guard gateway.isCurrent(context.binding) else { return .superseded }
        if let beforeTransmission { await beforeTransmission() }
        guard gateway.isCurrent(context.binding) else { return .superseded }
        let leases: [CDCRuntimeLease]
        do {
            leases = try frames.map { _ in try gateway.acquireLease() }
        } catch {
            return .superseded
        }
        guard leases.allSatisfy({ $0.binding == context.binding }) else { return .superseded }
        do {
            try await gateway.writeDeviceBusinessBatch(
                .snapshotFragment,
                payloads: frames.map(\.payload),
                using: leases,
                interFrameDelay: PauseCounter().nextDelay)
            return .submitted
        } catch {
            // Errors of the write-permit-invalidated kind mean the binding changed generation or the runtime paused; this snapshot does not belong to the current session.
            if CDCTransport.isFencedWriteError(error) { return .superseded }
            Self.logger.notice(
                "Snapshot batch was not written sequence=\(sequence) frames=\(frames.count) reason=\(String(describing: error), privacy: .public)")
            await gateway.requestReconnect(for: leases[0], reason: error.localizedDescription)
            return .unavailable
        }
    }
}
