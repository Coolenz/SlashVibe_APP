import Foundation

public enum ScreenFirmwareMaintenanceTransferError: Error, Sendable, Equatable, LocalizedError {
    case operationAlreadyActive
    case operationNotActive
    case transferNotPrepared
    case activationEndAlreadyAttempted
    case invalidLocalPayloadCap(Int)
    case invalidResponseTimeout
    case invalidImageSize(Int)
    case imageSizeMismatch(metadata: Int, contents: Int)
    case invalidDigest
    case imageDigestMismatch
    case unsupportedDevice
    case invalidAcknowledgement(String)
    case incompleteTransferStatus(
        written: Int,
        expected: Int,
        active: Bool,
        finished: Bool,
        partition: String
    )
    case invalidDoneEvidence(partition: String, byteCount: Int)
    case deviceRejected(String)
    case disconnected(String)
    case responseTimeout
    case responseStreamEnded
    case responseOverflow
    case unexpectedResult(String)

    public var errorDescription: String? {
        switch self {
        case .operationAlreadyActive:
            "A Screen firmware transfer is already active."
        case .operationNotActive:
            "There is no active Screen firmware transfer."
        case .transferNotPrepared:
            "The Screen firmware transfer has not reached activation."
        case .activationEndAlreadyAttempted:
            "Screen firmware activation END was already attempted."
        case .invalidLocalPayloadCap(let value):
            "The local Screen firmware payload cap must be positive, got \(value)."
        case .invalidResponseTimeout:
            "The Screen firmware response timeout must be positive."
        case .invalidImageSize(let value):
            "The Screen firmware image size is invalid: \(value) bytes."
        case .imageSizeMismatch(let metadata, let contents):
            "Firmware metadata declares \(metadata) bytes but the inspected artifact contains \(contents)."
        case .invalidDigest:
            "The inspected firmware SHA-256 is not a 32-byte hexadecimal digest."
        case .imageDigestMismatch:
            "The inspected firmware contents no longer match their SHA-256 metadata."
        case .unsupportedDevice:
            "Screen does not offer firmware installation on the maintenance address."
        case .invalidAcknowledgement(let detail):
            "Screen returned a mismatched maintenance acknowledgement: \(detail)."
        case .incompleteTransferStatus(let written, let expected, let active, let finished, let partition):
            "Screen transfer status is inconsistent: written=\(written), expected=\(expected), active=\(active), finished=\(finished), partition=\(partition)."
        case .invalidDoneEvidence(let partition, let byteCount):
            "Screen completion evidence is inconsistent: partition=\(partition), bytes=\(byteCount)."
        case .deviceRejected(let detail):
            "Screen rejected a maintenance request: \(detail)"
        case .disconnected(let reason):
            "Screen disconnected during firmware transfer: \(reason)"
        case .responseTimeout:
            "Screen did not respond before the firmware transfer deadline."
        case .responseStreamEnded:
            "Screen firmware response stream ended unexpectedly."
        case .responseOverflow:
            "Screen firmware responses exceeded the bounded pending mailbox."
        case .unexpectedResult(let detail):
            "Screen answered a maintenance request with an unexpected result: \(detail)."
        }
    }
}
