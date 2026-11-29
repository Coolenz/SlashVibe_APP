import Foundation

/// Shape of a single-directory scan failure result in the snapshot: directory name + human-readable reason (bad manifest, duplicate id,
/// etc.). The reason is developer-facing diagnostic text and is not localized.
public struct DevicePluginScanFailure: Sendable, Equatable {
    public let directoryName: String
    public let reason: String

    public init(directoryName: String, reason: String) {
        self.directoryName = directoryName
        self.reason = reason
    }
}
