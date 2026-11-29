import Foundation

/// Snapshot transaction chain: generates the next snapshot transaction from the baseline the device has confirmed, and maintains the snapshot number.
/// The real-device link (`DeviceRuntimeIPCProjectionPublisher`) and the device mirror each hold one; the encoding rules,
/// numbering start and baseline advancement exist only once. For the on-wire format see
/// `USBSnapshotTransaction`.
public struct USBSnapshotTransactionChain: Sendable {
    /// Generation result: a transaction is sent when it differs from the baseline, and none is sent when there is no difference.
    public enum Step: Sendable, Equatable {
        case transaction(USBSnapshotTransaction)
        case unchanged
    }

    /// The state the device has confirmed; when empty, the next transaction is a full snapshot.
    public private(set) var acknowledged: USBSnapshotState?
    /// The snapshot number increments from 1 within the current session: the on-wire snapshot number is non-zero, and 0 is rejected by the receiver.
    public private(set) var nextSnapshotNumber: UInt64 = 1

    private let codec = USBSnapshotCodec()

    public init() {}

    /// Generates the next transaction and advances the snapshot number. When there is no difference from the baseline it returns `unchanged` and the snapshot number does not move.
    /// Throws `USBSnapshotError` when it cannot be encoded, and neither the baseline nor the snapshot number moves.
    /// `taskCapacity` is the capacity of the device's task pool; when the task count exceeds it, this snapshot cannot be encoded.
    public mutating func makeTransaction(
        for snapshot: DisplaySnapshot,
        taskCapacity: Int
    ) throws -> Step {
        guard let transaction = try codec.makeTransaction(
            snapshot: snapshot,
            previous: acknowledged,
            snapshotNumber: nextSnapshotNumber,
            taskCapacity: taskCapacity) else { return .unchanged }
        nextSnapshotNumber &+= 1
        return .transaction(transaction)
    }

    /// The device confirmed a transaction: its result state becomes the new baseline.
    public mutating func acknowledge(_ transaction: USBSnapshotTransaction) {
        acknowledged = transaction.resultingState
    }

    /// The state kept by the device is untrustworthy (rejected for baseline inconsistency): clear the baseline, send a full snapshot next, and keep the snapshot number going.
    public mutating func dropBaseline() {
        acknowledged = nil
    }

    /// New session: the baseline is cleared and the snapshot number restarts from 1.
    public mutating func restart() {
        acknowledged = nil
        nextSnapshotNumber = 1
    }
}
