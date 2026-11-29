import Foundation

public struct ScreenUIAssetMetadata: Codable, Sendable, Equatable {
    public let byteCount: Int
    public let sha256: String
    public let schema: Int
    public let packVersion: String

    public init(byteCount: Int, sha256: String, schema: Int, packVersion: String) {
        self.byteCount = byteCount
        self.sha256 = sha256
        self.schema = schema
        self.packVersion = packVersion
    }
}

public struct ScreenUIAssetArtifact: Sendable, Equatable {
    public let metadata: ScreenUIAssetMetadata
    public let contents: Data
    public init(metadata: ScreenUIAssetMetadata, contents: Data) {
        self.metadata = metadata
        self.contents = contents
    }
}

public protocol ScreenUIAssetInspector: Sendable {
    func inspectAssets(at url: URL) throws -> ScreenUIAssetArtifact
}

public enum ScreenUIAssetError: Error, Sendable, Equatable, LocalizedError {
    case invalidArtifact(String)
    case unsupportedDevice
    case inconsistentDevice(String)
    case journalUpdateUnsupported

    public var errorDescription: String? {
        switch self {
        case .invalidArtifact(let detail): "Invalid Screen UI resource image: \(detail)"
        case .unsupportedDevice: "This Screen does not support the required UI resource bundle OTA contract."
        case .inconsistentDevice(let detail): "Screen bundle evidence is inconsistent: \(detail)"
        case .journalUpdateUnsupported: "The activation journal cannot persist a bundle activation barrier."
        }
    }
}

public struct ScreenUIAssetObservation: Codable, Sendable, Equatable {
    public let partition: String
    public let byteCount: Int
    public let sha256: String?
    public let schema: Int
    public let packVersion: String?
    public let ready: Bool
    public let verified: Bool
    public let bundleID: String?

    public init(partition: String, byteCount: Int, sha256: String?, schema: Int,
                packVersion: String?, ready: Bool, verified: Bool, bundleID: String?) {
        self.partition = partition
        self.byteCount = byteCount
        self.sha256 = sha256
        self.schema = schema
        self.packVersion = packVersion
        self.ready = ready
        self.verified = verified
        self.bundleID = bundleID
    }
}

public struct ScreenUIOTASlotObservation: Codable, Sendable, Equatable {
    public let slot: String
    public let phase: String
    public let bundleID: String?
    public let appSHA256: String?
    public let assetSHA256: String?
    public let assetByteCount: Int
    public init(slot: String, phase: String, bundleID: String?, appSHA256: String?,
                assetSHA256: String?, assetByteCount: Int) {
        self.slot = slot
        self.phase = phase
        self.bundleID = bundleID
        self.appSHA256 = appSHA256
        self.assetSHA256 = assetSHA256
        self.assetByteCount = assetByteCount
    }
}

public struct ScreenFirmwareBundleActivation: Codable, Sendable, Equatable {
    public let bundleID: String
    public let resources: ScreenUIAssetMetadata
    public let targetAssetsPartition: String
    public let originalRunningPartition: String
    public let originalConfiguredPartition: String
    public let originalELFSHA256: String
    public let appELFSHA256: String
    public let hardwareProfile: String?
    public var activationEndAttempted: Bool

    public init(bundleID: String, resources: ScreenUIAssetMetadata,
                targetAssetsPartition: String, originalRunningPartition: String,
                originalConfiguredPartition: String, originalELFSHA256: String,
                appELFSHA256: String, hardwareProfile: String? = nil, activationEndAttempted: Bool = false) {
        self.bundleID = bundleID
        self.resources = resources
        self.targetAssetsPartition = targetAssetsPartition
        self.originalRunningPartition = originalRunningPartition
        self.originalConfiguredPartition = originalConfiguredPartition
        self.originalELFSHA256 = originalELFSHA256
        self.appELFSHA256 = appELFSHA256
        self.hardwareProfile = hardwareProfile
        self.activationEndAttempted = activationEndAttempted
    }
}

public protocol ScreenFirmwareBundleTransferPort: ScreenFirmwareTransferPort {
    func prepareBundle(
        image: ScreenFirmwareImageArtifact,
        assets: ScreenUIAssetArtifact,
        original: ScreenFirmwareDeviceObservation,
        beforeBegin: @escaping @Sendable (String, ScreenFirmwareBundleActivation) async throws -> ScreenFirmwareActivationRecord,
        progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void
    ) async throws -> ScreenFirmwarePreparedTransfer
}
