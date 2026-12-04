import Foundation

/// Plugin surface consolidated snapshot: plugins are ordered by id lexicographically, so the presentation order is stable.
/// The display source (who is shown on the device screen) belongs to the on-screen service and is published through its own state stream, not in this snapshot.
public struct DevicePluginSnapshot: Sendable, Equatable {
    public let plugins: [DevicePluginStatus]
    /// Failed directories of the most recent scan (bad manifest, duplicate id): a manually pasted drop path
    /// has no import gate to report errors, so the snapshot is its only visible surface.
    public var scanFailures: [DevicePluginScanFailure]
    /// The enablement state file cannot be read: this host run did not auto-launch any plugin
    /// (plugin-package-v1 "Enablement state").
    public var enablementLoadFailed: Bool

    public init(
        plugins: [DevicePluginStatus],
        scanFailures: [DevicePluginScanFailure] = [],
        enablementLoadFailed: Bool = false
    ) {
        self.plugins = plugins.sorted { $0.manifest.id < $1.manifest.id }
        self.scanFailures = scanFailures
        self.enablementLoadFailed = enablementLoadFailed
    }
}
