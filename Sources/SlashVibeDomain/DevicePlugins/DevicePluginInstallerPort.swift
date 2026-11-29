import Foundation

/// Asset package import draft: a temporary directory that inspect has unpacked and validated; before commit it is not an official
/// plugin (not in the scan directory), and discard clears it together with the temporary area.
public struct DevicePluginPackageDraft: Sendable, Equatable {
    public let manifest: DevicePluginManifest
    /// Plugin root directory in the unpack temporary area (after commit places it, this is the plugin install directory).
    public let stagingDirectory: URL

    public init(manifest: DevicePluginManifest, stagingDirectory: URL) {
        self.manifest = manifest
        self.stagingDirectory = stagingDirectory
    }
}

/// Classification of asset package install/uninstall failures. Structure/manifest problems give the importer a precise reason (payload-level report,
/// fixed by switching the package); placement and deletion failures are host-side I/O faults.
public enum DevicePluginInstallError: Error, Sendable, Equatable {
    case archiveUnreadable(String)
    case invalidStructure(String)
    case invalidManifest(DevicePluginManifestError)
    case installFailed(String)
}

/// Asset package install/uninstall port: a package = same structure as the install directory (the zip unpacks to exactly one root directory containing a valid
/// manifest.json); import only validates "the package itself" -- everything environment-dependent such as engine resolution and version satisfaction
/// is deferred to launch-time diagnosis. The placement contract of commit includes stripping quarantine and normalizing the entry's executable bit.
/// Same-id replacement (upgrade path) is indicated by the caller through existingDirectory, and the hosted config file is kept.
public protocol DevicePluginInstallerPort: Sendable {
    /// Unpacks (zip) or copies (plugin folder, source kept) to the temporary area with validation: structure and manifest validity (version is required at manifest
    /// parsing, the same rule as the scan surface). On failure the temporary area cleans itself up.
    func inspect(archiveURL: URL) async throws(DevicePluginInstallError) -> DevicePluginPackageDraft
    /// Places it as the official plugin directory: when existingDirectory is non-nil, replaces by directory swap (on failure rolls back
    /// and restores the original directory); when nil, places it under the package root directory name. On success returns the discovered-state plugin.
    func commit(
        _ draft: DevicePluginPackageDraft,
        replacing existingDirectory: URL?
    ) async throws(DevicePluginInstallError) -> DiscoveredDevicePlugin
    /// Uninstall cleanup: deletes the plugin install directory and the hosted config file (`plugin-configs/<id>.json`).
    /// The plugin's record in the enablement state file is the third footprint, removed in the same uninstall by assets and config.
    func uninstall(directory: URL, pluginID: String) async throws(DevicePluginInstallError)
    /// Export: compresses the plugin install directory into a zip at the target path. The package contains only the plugin's own assets;
    /// hosted config and secrets do not travel with the package.
    func archive(pluginDirectory: URL, to destinationURL: URL) async throws(DevicePluginInstallError)
}
