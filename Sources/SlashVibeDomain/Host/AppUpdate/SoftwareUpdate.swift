import Foundation

public enum SoftwareUpdatePhase: String, Codable, Sendable, Equatable {
    case idle
    case checking
    case upToDate
    case available
    case downloading
    case readyToInstall
    case installing
    /// The install action is complete (replaced in place or copied to the manual drag location), awaiting restart to take effect.
    case installed
}

public struct SoftwareUpdateFailure: Codable, Sendable, Equatable {
    public let description: String
    /// Network-type failures are retryable; withdrawal/validation failures need a recheck or a new release, and retrying is meaningless.
    public let isRetryable: Bool

    public init(description: String, isRetryable: Bool) {
        self.description = description
        self.isRetryable = isRetryable
    }
}

/// Software update runtime snapshot. When phase == .available, available is non-empty;
/// update prompts are always presented by the UI as a badge (phase == .available), with no popup and no persisted prompt fact.
public struct SoftwareUpdateSnapshot: Codable, Sendable, Equatable {
    public var phase: SoftwareUpdatePhase = .idle
    public var currentVersion: String = ""
    public var available: AppUpdateEntry?
    public var downloadedBytes: Int64 = 0
    public var totalBytes: Int64 = 0
    public var stagedPackageURL: URL?
    public var manualDragAppURL: URL?
    public var failure: SoftwareUpdateFailure?

    public init() {}

    public var isBusy: Bool {
        phase == .checking || phase == .downloading || phase == .installing
    }
}

/// Software update state across launches (persisted to disk).
/// stagedAppDownload is written when the download completes: after restart, a running version ≥ the recorded version proves the install succeeded,
/// and the corresponding staged file and record are cleared; otherwise they are kept for manual reinstall.
public struct SoftwareUpdatePersistedState: Codable, Sendable, Equatable {
    public struct StagedAppDownload: Codable, Sendable, Equatable {
        public let version: String
        public let sha256: String

        public init(version: String, sha256: String) {
            self.version = version
            self.sha256 = sha256
        }
    }

    public var stagedAppDownload: StagedAppDownload?

    public init(stagedAppDownload: StagedAppDownload? = nil) {
        self.stagedAppDownload = stagedAppDownload
    }
}

public protocol SoftwareUpdateStateStore: Sendable {
    func load() async throws -> SoftwareUpdatePersistedState?
    func save(_ state: SoftwareUpdatePersistedState) async throws
}
