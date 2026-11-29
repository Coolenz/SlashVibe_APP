import Foundation

public struct ScreenFirmwareImageMetadata: Codable, Sendable, Equatable {
    public let url: URL
    public let displayName: String
    public let projectName: String
    public let version: String
    public let buildDate: String
    public let byteCount: Int
    public let sha256: String
    public let elfSHA256: String?

    public init(
        url: URL,
        displayName: String,
        projectName: String,
        version: String,
        buildDate: String,
        byteCount: Int,
        sha256: String,
        elfSHA256: String? = nil
    ) {
        self.url = url
        self.displayName = displayName
        self.projectName = projectName
        self.version = version
        self.buildDate = buildDate
        self.byteCount = byteCount
        self.sha256 = sha256
        self.elfSHA256 = elfSHA256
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
    func inspectImage(at url: URL) throws -> ScreenFirmwareImageArtifact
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
