import Foundation

/// A plugin found by scanning: manifest + install directory (the base for resolving the entry relative path).
public struct DiscoveredDevicePlugin: Sendable, Equatable {
    public let manifest: DevicePluginManifest
    public let directory: URL

    public init(manifest: DevicePluginManifest, directory: URL) {
        self.manifest = manifest
        self.directory = directory
    }
}

/// Single-plugin result of a directory scan: the directory name is reported along with the failure, for locating and logging.
public enum DevicePluginScanOutcome: Sendable, Equatable {
    case loaded(DiscoveredDevicePlugin)
    case failed(directoryName: String, error: DevicePluginManifestError)
}
