import Foundation

/// Update package reference: shared by the App DMG, P4 image, P4 UI resources and TX/RX firmware.
/// sha256 is 64 lowercase hex characters, validated in streaming after download; sizeBytes is the progress denominator and traffic estimate.
/// The download domain is fixed to the CloudFront public URL (download.slashvibe.ai), enforced by server gate tests.
public struct UpdatePackageReference: Sendable, Equatable, Codable {
    public let url: URL
    public let sha256: String
    public let sizeBytes: Int64

    public init(url: URL, sha256: String, sizeBytes: Int64) {
        self.url = url
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
    }
}
