import Foundation

public enum ScreenFirmwareUpdatePhase: String, Codable, Sendable, Equatable {
    case idle
    case preparing
    case transferring
    case awaitingReconciliation
    case outcomeUnknown
    case failed
}

public struct ScreenFirmwareTransferProgress: Codable, Sendable, Equatable {
    public let completedByteCount: Int
    public let totalByteCount: Int

    public init(completedByteCount: Int, totalByteCount: Int) {
        self.completedByteCount = completedByteCount
        self.totalByteCount = totalByteCount
    }
}

public struct ScreenFirmwarePreparedTransfer: Sendable, Equatable {
    public let targetPartition: String
    public let progress: ScreenFirmwareTransferProgress
    public let activationRecord: ScreenFirmwareActivationRecord?

    public init(targetPartition: String, progress: ScreenFirmwareTransferProgress,
                activationRecord: ScreenFirmwareActivationRecord? = nil) {
        self.targetPartition = targetPartition
        self.progress = progress
        self.activationRecord = activationRecord
    }
}

public struct ScreenFirmwareUpdateFailure: Codable, Sendable, Equatable {
    public let description: String
    public let requiresReconciliation: Bool
    /// `String(reflecting:)` at capture time: the error type's case name and associated values, which the UI uses so a single screenshot can locate the root cause.
    /// Optional field: nil when decoding a record that lacks this key.
    public let diagnostic: String?

    public init(description: String, requiresReconciliation: Bool, diagnostic: String? = nil) {
        self.description = description
        self.requiresReconciliation = requiresReconciliation
        self.diagnostic = diagnostic
    }
}

public struct ScreenFirmwareUpdateSnapshot: Codable, Sendable, Equatable {
    public let phase: ScreenFirmwareUpdatePhase
    public let image: ScreenFirmwareImageMetadata?
    public let progress: ScreenFirmwareTransferProgress?
    public let targetPartition: String?
    public let failure: ScreenFirmwareUpdateFailure?

    public init(
        phase: ScreenFirmwareUpdatePhase,
        image: ScreenFirmwareImageMetadata?,
        progress: ScreenFirmwareTransferProgress?,
        targetPartition: String?,
        failure: ScreenFirmwareUpdateFailure?
    ) {
        self.phase = phase
        self.image = image
        self.progress = progress
        self.targetPartition = targetPartition
        self.failure = failure
    }

    public static let idle = ScreenFirmwareUpdateSnapshot(
        phase: .idle,
        image: nil,
        progress: nil,
        targetPartition: nil,
        failure: nil
    )

    public var allowsImageSelection: Bool {
        switch phase {
        case .idle:
            true
        case .failed:
            failure?.requiresReconciliation != true
        case .preparing, .transferring, .awaitingReconciliation, .outcomeUnknown:
            false
        }
    }
}

public protocol ScreenFirmwareTransferPort: ScreenFirmwareActivationEndPort {
    func prepare(
        image: ScreenFirmwareImageArtifact,
        progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void
    ) async throws -> ScreenFirmwarePreparedTransfer

    func release() async
}

public enum ScreenFirmwareUpdateError: Error, Sendable, Equatable, LocalizedError {
    case installationAlreadyInProgress
    case activationBlocked(ScreenFirmwareActivationStatus)
    case transferFailed(String)

    public var errorDescription: String? {
        switch self {
        case .installationAlreadyInProgress:
            return "A Screen firmware installation is already in progress."
        case .activationBlocked(let status):
            switch status {
            case .clear:
                return "Screen firmware activation is not blocked."
            case .outcomeUnknown(let record):
                return "Screen firmware activation \(record.operationID.uuidString) is not confirmed yet; it is checked automatically on the next connection."
            case .journalUnreadable(let detail):
                return "The Screen firmware activation journal is unreadable: \(detail)"
            }
        case .transferFailed(let detail):
            return "Screen firmware transfer failed: \(detail)"
        }
    }
}
