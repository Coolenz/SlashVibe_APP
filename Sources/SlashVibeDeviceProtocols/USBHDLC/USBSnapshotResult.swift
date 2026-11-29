import Foundation

/// The rejection reason the device gives in `0x7f`.
public enum USBSnapshotRejectReason {
    /// The baseline is inconsistent, or the device has not yet bound a session. Sending the latest full snapshot recovers it.
    public static let baselineMismatch: UInt8 = 1
    /// Illegal data: a fragment, CRC, operation or field violation. A device internal lock timeout also replies with this reason.
    public static let invalidPayload: UInt8 = 2
    public static let capacityExceeded: UInt8 = 3
    /// The result digest the device recomputed does not match the one declared in the transaction header.
    public static let digestMismatch: UInt8 = 4
}

/// The device's result for a snapshot: `0x7e` committed, `0x7f` rejected.
/// Firmware: `components/sv_hostlink/src/session/slashvibe_hostlink.c`.
public struct USBSnapshotResult: Sendable, Equatable, Codable {
    public enum Outcome: Sendable, Equatable, Codable {
        /// `duplicate` being true means the device recognized this as a retransmission of an already committed transaction and only resent the acknowledgement.
        case committed(version: UInt32, digest: UInt32, duplicate: Bool)
        case rejected(reason: UInt8)
    }

    /// Length of the committed body: type, snapshot number, version, digest and duplicate flag.
    static let committedBodyLength = 18
    /// Length of the rejected body: type, snapshot number and reason.
    static let rejectedBodyLength = 10

    public let snapshotNumber: UInt64
    public let outcome: Outcome

    public init(snapshotNumber: UInt64, outcome: Outcome) {
        self.snapshotNumber = snapshotNumber
        self.outcome = outcome
    }

    /// Parses the body of one result frame on address 1. Returns nil when the type or length does not match.
    public init?(body: Data) {
        let start = body.startIndex
        guard let type = body.first, let businessType = USBDeviceBusinessType(rawValue: type) else { return nil }
        switch businessType {
        case .snapshotCommitted:
            guard body.count == Self.committedBodyLength else { return nil }
            snapshotNumber = USBHDLCLittleEndian.readUInt64(body, at: body.index(start, offsetBy: 1))
            outcome = .committed(
                version: USBHDLCLittleEndian.readUInt32(body, at: body.index(start, offsetBy: 9)),
                digest: USBHDLCLittleEndian.readUInt32(body, at: body.index(start, offsetBy: 13)),
                duplicate: body[body.index(start, offsetBy: 17)] != 0)
        case .snapshotRejected:
            guard body.count == Self.rejectedBodyLength else { return nil }
            snapshotNumber = USBHDLCLittleEndian.readUInt64(body, at: body.index(start, offsetBy: 1))
            outcome = .rejected(reason: body[body.index(start, offsetBy: 9)])
        default:
            return nil
        }
    }
}
