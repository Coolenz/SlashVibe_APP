// Private helper DTOs; compatibility is covered by OTA command tests.
import Foundation

enum DeviceFirmwareTarget: String, Codable, Sendable, Equatable {
    case p4, tx, rx
}

enum DeviceFirmwareUpdatePhase: String, Codable, Sendable, Equatable {
    case idle, preparing, transferring, confirming, succeeded, failed, outcomeUnknown
}

struct DeviceFirmwareImageMetadata: Codable, Sendable, Equatable {
    let target: DeviceFirmwareTarget
    let productID: String
    let version: String
    let revision: UInt32?
    let byteCount: Int
    let sha256: String
    let crc16: UInt16?

    init(target: DeviceFirmwareTarget, productID: String, version: String,
                revision: UInt32? = nil, byteCount: Int, sha256: String, crc16: UInt16? = nil) {
        self.target = target
        self.productID = productID
        self.version = version
        self.revision = revision
        self.byteCount = byteCount
        self.sha256 = sha256
        self.crc16 = crc16
    }
}

struct DeviceFirmwareUpdateSnapshot: Codable, Sendable, Equatable {
    var operationID: UUID?
    var target: DeviceFirmwareTarget
    var phase: DeviceFirmwareUpdatePhase
    var image: DeviceFirmwareImageMetadata?
    var progress: ScreenFirmwareTransferProgress?
    var observation: MicFirmwareObservation?
    var screen: ScreenFirmwareUpdateSnapshot?
    var inspection: ScreenFirmwareDeviceInspection?
    var failure: ScreenFirmwareUpdateFailure?

    init(target: DeviceFirmwareTarget, phase: DeviceFirmwareUpdatePhase = .idle,
                operationID: UUID? = nil, image: DeviceFirmwareImageMetadata? = nil) {
        self.target = target
        self.phase = phase
        self.operationID = operationID
        self.image = image
    }
}


struct MicFirmwareObservation: Codable, Sendable, Equatable {
    let state: UInt8
    let detail: UInt8
    let nextOffset: Int
    let maximumChunkSize: Int
    let revision: UInt32

    init(state: UInt8, detail: UInt8, nextOffset: Int, maximumChunkSize: Int, revision: UInt32) {
        self.state = state
        self.detail = detail
        self.nextOffset = nextOffset
        self.maximumChunkSize = maximumChunkSize
        self.revision = revision
    }

    var isRunning: Bool { state == 0 && detail == 0 && nextOffset == 0 }
}
