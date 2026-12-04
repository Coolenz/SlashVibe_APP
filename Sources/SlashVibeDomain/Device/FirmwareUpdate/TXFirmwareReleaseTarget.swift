import Foundation

/// TX target (transmitter = controller). No requiresTxVersion — TX has no dependency on its own version.
/// url/sha256/sizeBytes are flattened to match the server wire format; `package` is the derived triple from the downloader's point of view.
public struct TXFirmwareReleaseTarget: Sendable, Equatable, Codable {
    public let version: TXFirmwareVersion
    public let url: URL
    public let sha256: String
    public let sizeBytes: Int64

    public init(version: TXFirmwareVersion, url: URL, sha256: String, sizeBytes: Int64) {
        self.version = version
        self.url = url
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
    }

    public var package: UpdatePackageReference {
        UpdatePackageReference(url: url, sha256: sha256, sizeBytes: sizeBytes)
    }
}
