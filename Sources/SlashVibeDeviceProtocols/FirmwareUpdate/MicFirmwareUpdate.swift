import Foundation
import SlashVibeDomain

public struct MicFirmwareArtifact: Sendable, Equatable {
    public let metadata: DeviceFirmwareImageMetadata
    public let contents: Data

    public init(metadata: DeviceFirmwareImageMetadata, contents: Data) {
        self.metadata = metadata
        self.contents = contents
    }
}

public struct MicFirmwareObservation: Codable, Sendable, Equatable {
    public let state: UInt8
    public let detail: UInt8
    public let nextOffset: Int
    public let maximumChunkSize: Int
    public let revision: UInt32

    public init(state: UInt8, detail: UInt8, nextOffset: Int, maximumChunkSize: Int, revision: UInt32) {
        self.state = state
        self.detail = detail
        self.nextOffset = nextOffset
        self.maximumChunkSize = maximumChunkSize
        self.revision = revision
    }

    public var isRunning: Bool { state == 0 && detail == 0 && nextOffset == 0 }
}

public protocol MicFirmwareImageInspector: Sendable {
    func inspect(target: DeviceFirmwareTarget, imageURL: URL, manifestURL: URL?) throws -> MicFirmwareArtifact
}

public enum MicFirmwareImageError: Error, Sendable, Equatable, LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let reason): "Invalid microphone firmware: \(reason)" }
    }
}

public protocol MicFirmwareSessionStarter: Sendable {
    func acquire(target: DeviceFirmwareTarget) async throws -> any MicFirmwareSession
}

public protocol MicFirmwareSession: Sendable {
    func query() async throws -> MicFirmwareObservation
    func begin(image: MicFirmwareArtifact) async throws -> MicFirmwareObservation
    func writeChunk(offset: Int, data: Data) async throws -> MicFirmwareObservation
    func end() async throws -> MicFirmwareObservation
    func abort() async throws -> MicFirmwareObservation
    func release() async
}

public enum MicFirmwareTransportError: Error, Sendable, Equatable, LocalizedError {
    case unavailable(String)
    case unsupportedCapability
    case timeout
    case disconnected(String)
    case deviceRejected(String)
    case unexpectedResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): "Microphone maintenance unavailable: \(reason)"
        case .unsupportedCapability: "P4 does not advertise the required microphone OTA capability."
        case .timeout: "Microphone OTA response timed out."
        case .disconnected(let reason): "P4 disconnected: \(reason)"
        case .deviceRejected(let reason): "Device rejected OTA: \(reason)"
        case .unexpectedResponse(let reason): "Unexpected microphone OTA response: \(reason)"
        }
    }
}
