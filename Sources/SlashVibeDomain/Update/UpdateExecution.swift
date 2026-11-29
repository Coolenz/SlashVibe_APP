import Foundation

/// Update package download port (implemented by Infrastructure's UpdatePackageDownloader).
/// Application triggers downloads through this port; the withdrawal-window recheck is handled inside the implementation.
public protocol UpdatePackageDownloadPort: Sendable {
    func download(_ package: UpdatePackageReference,
                  manifestSource: any UpdateManifestSource,
                  appVersion: String,
                  channel: UpdateChannel,
                  progress: (@Sendable (Int64) -> Void)?) async throws -> URL

    /// Delete the specified content-addressed staged items (completed files and resume fragments); nonexistence is not an error.
    /// Used to clear staging after install verification succeeds.
    func removeStagedPackage(sha256: String) async throws
}

public enum UpdatePackageDownloadError: Error, Sendable, Equatable, LocalizedError {
    /// Withdrawal window: before a download starts, recheck the manifest to see whether the entry was withdrawn or its SHA256 changed —
    /// constraints are in docs/modules/EmbeddedSystemIntegration/update-distribution.md "withdrawal window".
    case withdrawn(url: URL)
    /// Streaming validation after download completion failed; the fragments are deleted and the next attempt re-downloads from scratch.
    case checksumMismatch(expected: String, actual: String, url: URL)
    case serverRejected(status: Int)
    /// 206 but Content-Range does not match the request start and is not 0 (the server's resume semantics are broken).
    case unexpectedResponse(String)

    public var errorDescription: String? {
        switch self {
        case .withdrawn(let url):
            return "Update package was withdrawn before download started: \(url.lastPathComponent)"
        case .checksumMismatch:
            return "Downloaded package failed SHA256 verification; the staged copy was discarded."
        case .serverRejected(let status):
            return "Download request rejected by server (HTTP \(status)); retry later."
        case .unexpectedResponse(let detail):
            return "Unexpected download server response: \(detail)"
        }
    }
}

public enum AppPackageInstallError: Error, Sendable, Equatable {
    case dmgMountFailed(String)
    case appNotFound(mountPoint: URL)
    /// Validation failed: any of signature integrity, notarization, TeamID, bundle id failed; the string is for diagnostic logs.
    case verificationFailed(String)
    case installFailed(String)
}

public enum AppPackageInstallOutcome: Sendable, Equatable {
    /// Replaced in place, appURL points to the new version .app; the restart action is initiated by the App layer.
    case installed(appURL: URL)
    /// The current install location is not writable: the validated .app was copied to appURL (under the staging area manual/), guiding a manual drag.
    case manualDragRequired(appURL: URL)
}

/// Software package install port (implemented by Infrastructure's AppPackageInstaller).
public protocol AppPackageInstallPort: Sendable {
    func install(fromDMG dmgURL: URL, currentAppURL: URL) async throws -> AppPackageInstallOutcome
}
