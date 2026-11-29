import Foundation

/// Written before END; retained until the target revision is observed stable.
public struct MicFirmwareActivationRecord: Codable, Sendable, Equatable {
    public let operationID: UUID
    public let image: DeviceFirmwareImageMetadata
    public let createdAt: Date

    public init(operationID: UUID, image: DeviceFirmwareImageMetadata, createdAt: Date = Date()) {
        self.operationID = operationID
        self.image = image
        self.createdAt = createdAt
    }
}

public protocol MicFirmwareActivationJournalStore: Sendable {
    func load() async throws -> MicFirmwareActivationRecord?
    func reserve(_ record: MicFirmwareActivationRecord) async throws
    func resolve(operationID: UUID) async throws
    func archiveFailedUpdate() async throws
}

public extension MicFirmwareActivationJournalStore {
    func archiveFailedUpdate() async throws {
        throw MicFirmwareJournalError.writeFailed("Activation archive is not supported.")
    }
}

public enum MicFirmwareJournalError: Error, Sendable, Equatable, LocalizedError {
    case unreadable(String)
    case writeFailed(String)
    case pendingActivation
    case identityMismatch

    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason): "Microphone activation journal is unreadable: \(reason)"
        case .writeFailed(let reason): "Cannot persist microphone activation: \(reason)"
        case .pendingActivation: "A microphone activation is pending reconciliation."
        case .identityMismatch: "The microphone activation record changed."
        }
    }
}
