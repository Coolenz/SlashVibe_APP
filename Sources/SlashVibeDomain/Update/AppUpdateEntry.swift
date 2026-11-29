import Foundation

/// Software update entry (the app field of the `POST /v1/update/check` response).
/// url/sha256/sizeBytes are flattened to align with the server wire; `package` is the derived triple from the downloader's point of view.
/// Whether it applies to the current App/system is decided by Application (strict update + system version threshold); Domain only carries data.
public struct AppUpdateEntry: Sendable, Equatable, Codable {
    public let version: String       // major.minor.patch
    public let minMacOS: String?     // nil = no restriction
    public let url: URL
    public let sha256: String
    public let sizeBytes: Int64
    public let notesZh: String
    public let notesEn: String

    public init(version: String, minMacOS: String?, url: URL, sha256: String,
                sizeBytes: Int64, notesZh: String, notesEn: String) {
        self.version = version
        self.minMacOS = minMacOS
        self.url = url
        self.sha256 = sha256
        self.sizeBytes = sizeBytes
        self.notesZh = notesZh
        self.notesEn = notesEn
    }

    public var package: UpdatePackageReference {
        UpdatePackageReference(url: url, sha256: sha256, sizeBytes: sizeBytes)
    }
}
