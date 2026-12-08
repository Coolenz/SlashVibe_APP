import Foundation

/// P4 target: image and UI asset bundle come as a pair; assets omitted = image only.
/// url/sha256/sizeBytes are flattened to match the server wire format; `package` is the derived triple from the downloader's point of view.
/// requiresTxVersion declares the minimum TX version this P4 firmware requires — when the TX reported by the device is lower than it,
/// the client does not recommend this combination (prompts to contact support) and does not attempt to update TX.
public struct P4FirmwareReleaseTarget: Sendable, Equatable, Codable {
    public let version: P4FirmwareVersion
    public let url: URL
    public let sha256: String
    public let sizeBytes: Int64
    public let assets: UpdatePackageReference?
    public let requiresTxVersion: TXFirmwareVersion?
    public let layoutSHA256: String?

    private enum CodingKeys: String, CodingKey {
        case version, url, sha256, sizeBytes, assets, requiresTxVersion
        case layoutSHA256 = "layout_sha256"
    }

    public init(version: P4FirmwareVersion, url: URL, sha256: String, sizeBytes: Int64,
                assets: UpdatePackageReference? = nil, requiresTxVersion: TXFirmwareVersion?, layoutSHA256: String? = nil) {
        self.version = version
        self.url = url
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.assets = assets
        self.requiresTxVersion = requiresTxVersion
        self.layoutSHA256 = layoutSHA256
    }

    public var package: UpdatePackageReference {
        UpdatePackageReference(url: url, sha256: sha256, sizeBytes: sizeBytes)
    }
}
