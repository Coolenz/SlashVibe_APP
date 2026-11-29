import Foundation
import SlashVibeDomain

public enum DeviceFirmwareUpdatePhase: String, Codable, Sendable, Equatable {
    case idle, preparing, transferring, confirming, succeeded, failed, outcomeUnknown
}

public struct DeviceFirmwareImageMetadata: Codable, Sendable, Equatable {
    public let target: DeviceFirmwareTarget
    public let productID: String
    public let version: String
    public let revision: UInt32?
    public let byteCount: Int
    public let sha256: String
    public let crc16: UInt16?
    /// Byte count of the UI resource bundle for the P4 target (needed for the unified progress weight); always nil for other targets.
    /// Optional field: nil by default when decoding an old activation journal.
    public let assetsByteCount: Int?

    public init(target: DeviceFirmwareTarget, productID: String, version: String,
                revision: UInt32? = nil, byteCount: Int, sha256: String, crc16: UInt16? = nil,
                assetsByteCount: Int? = nil) {
        self.target = target
        self.productID = productID
        self.version = version
        self.revision = revision
        self.byteCount = byteCount
        self.sha256 = sha256
        self.crc16 = crc16
        self.assetsByteCount = assetsByteCount
    }
}

public struct DeviceFirmwareUpdateSnapshot: Codable, Sendable, Equatable {
    public var operationID: UUID?
    public var target: DeviceFirmwareTarget
    public var phase: DeviceFirmwareUpdatePhase
    public var image: DeviceFirmwareImageMetadata?
    public var progress: ScreenFirmwareTransferProgress?
    public var observation: MicFirmwareObservation?
    public var screen: ScreenFirmwareUpdateSnapshot?
    public var inspection: ScreenFirmwareDeviceInspection?
    public var failure: ScreenFirmwareUpdateFailure?

    public init(target: DeviceFirmwareTarget, phase: DeviceFirmwareUpdatePhase = .idle,
                operationID: UUID? = nil, image: DeviceFirmwareImageMetadata? = nil) {
        self.target = target
        self.phase = phase
        self.operationID = operationID
        self.image = image
    }
}

public enum DeviceFirmwareUpdateError: Error, Sendable, Equatable, LocalizedError {
    case busy
    case invalidRequest(String)
    case unresolvedActivation
    case installationUnverified

    public var errorDescription: String? {
        switch self {
        case .busy: "Another device firmware operation is in progress."
        case .invalidRequest(let reason): reason
        case .unresolvedActivation: "Verify the pending device activation, or end the failed task before retrying."
        case .installationUnverified: "The target revision was not continuously confirmed. Verify the result, or end the failed task before retrying."
        }
    }
}
