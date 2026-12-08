import Foundation
import SlashVibeDomain

public struct ScreenFirmwareImageMetadata: Codable, Sendable, Equatable {
    public let url: URL
    public let displayName: String
    public let projectName: String
    public let version: String
    public let buildDate: String
    public let byteCount: Int
    public let sha256: String
    public let elfSHA256: String?
    public let layoutSHA256: String?

    public init(
        url: URL,
        displayName: String,
        projectName: String,
        version: String,
        buildDate: String,
        byteCount: Int,
        sha256: String,
        elfSHA256: String? = nil,
        layoutSHA256: String? = nil
    ) {
        self.url = url
        self.displayName = displayName
        self.projectName = projectName
        self.version = version
        self.buildDate = buildDate
        self.byteCount = byteCount
        self.sha256 = sha256
        self.elfSHA256 = elfSHA256
        self.layoutSHA256 = layoutSHA256
    }

    public func requireInstallableLayout() throws {
        guard let layoutSHA256 else { throw ScreenFirmwareLayoutError.missingManifest }
        guard layoutSHA256 == ScreenFirmwareLayout.sha256 else {
            throw ScreenFirmwareLayoutError.incompatibleImage
        }
    }
}

public struct ScreenFirmwareImageArtifact: Sendable, Equatable {
    public let metadata: ScreenFirmwareImageMetadata
    public let contents: Data

    public init(metadata: ScreenFirmwareImageMetadata, contents: Data) {
        self.metadata = metadata
        self.contents = contents
    }
}

public protocol ScreenFirmwareImageInspector: Sendable {
    func inspectImage(at url: URL, manifestURL: URL?) throws -> ScreenFirmwareImageArtifact
}

public extension ScreenFirmwareImageInspector {
    func inspectImage(at url: URL) throws -> ScreenFirmwareImageArtifact {
        try inspectImage(at: url, manifestURL: nil)
    }
}

public struct ScreenFirmwareLayoutManifest: Codable, Sendable, Equatable {
    public let imageSHA256: String
    public let layoutSHA256: String

    public init(release: P4FirmwareReleaseTarget) throws(ScreenFirmwareLayoutError) {
        guard let layout = release.layoutSHA256?.lowercased(), layout == ScreenFirmwareLayout.sha256,
              release.assets == nil else {
            throw .incompatibleRemoteManifest
        }
        imageSHA256 = release.sha256.lowercased()
        layoutSHA256 = layout
    }

    private enum CodingKeys: String, CodingKey {
        case imageSHA256 = "sha256"
        case layoutSHA256 = "layout_sha256"
    }
}

public enum ScreenFirmwareLayout {
    public static let profile = "real_v6_boe_3_97_no_small"
    public static let appMaximum = 0x7F0000
    public static let sha256 = "dd46f8c28cfa1d5383f756166531fd25f1d62ae55772b3f506ab6d6764aa3da3"

    public static func matches(_ layout: USBMaintenanceScreenLayout) -> Bool {
        layout.appSlotByteCount == UInt32(appMaximum)
            && layout.layoutSHA256 == sha256
            && layout.profile == profile
    }
}

public enum ScreenFirmwareLayoutError: Error, Sendable, Equatable, LocalizedError {
    case missingManifest
    case invalidManifest
    case incompatibleImage
    case incompatibleRemoteManifest
    case deviceRequiresROMMigration

    public var errorDescription: String? {
        switch self {
        case .missingManifest:
            "Select a Screen firmware image with its partition layout manifest."
        case .invalidManifest:
            "The Screen partition layout manifest is invalid or does not match the firmware image."
        case .incompatibleImage:
            "This firmware image targets a different Screen partition layout."
        case .incompatibleRemoteManifest:
            "The Screen update requires a compatible single-image release. Re-check after the release is corrected."
        case .deviceRequiresROMMigration:
            "This Screen needs a one-time ROM migration. Use the board’s BOOT button and the V6 maintenance tool."
        }
    }
}

public enum ScreenFirmwareImagePreflightError: Error, Sendable, Equatable, LocalizedError {
    case unreadable
    case notRegularFile
    case empty
    case imageTooLarge(actual: Int, maximum: Int)
    case invalidFormat(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable:
            return "The selected firmware image cannot be read."
        case .notRegularFile:
            return "The selected firmware image is not a regular file."
        case .empty:
            return "The selected firmware image is empty."
        case .imageTooLarge(let actual, let maximum):
            return "Firmware image is \(actual) bytes; the configured limit is \(maximum) bytes."
        case .invalidFormat(let reason):
            return "Invalid ESP32-P4 firmware image: \(reason)"
        }
    }
}
