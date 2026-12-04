import Foundation

/// RX target (receiver = 2.4GHz receiver module). requiresTxVersion declares the minimum TX version this RX firmware requires.
/// url/sha256/sizeBytes are flattened to match the server wire format; `package` is the derived triple from the downloader's point of view.
public struct RXFirmwareReleaseTarget: Sendable, Equatable, Codable {
    public let version: RXFirmwareVersion
    public let url: URL
    public let sha256: String
    public let sizeBytes: Int64
    public let requiresTxVersion: TXFirmwareVersion?

    public init(version: RXFirmwareVersion, url: URL, sha256: String, sizeBytes: Int64,
                requiresTxVersion: TXFirmwareVersion?) {
        self.version = version
        self.url = url
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.requiresTxVersion = requiresTxVersion
    }

    public var package: UpdatePackageReference {
        UpdatePackageReference(url: url, sha256: sha256, sizeBytes: sizeBytes)
    }
}
