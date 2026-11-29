import Foundation
import SlashVibeDomain

/// Plugin configuration hosting: one JSON file per plugin stores the effective values (defaults already merged). Directory 0700,
/// file 0600 -- secrets and configuration are in the same file (ADR 0007 decision 4), and permission tightening follows the in-repo two-step
/// precedent (chmod after atomic write; directory attributes only apply to newly created directories, and the existing permissions of the SlashVibe parent directory
/// are not changed). The error detail does not carry configuration values.
public struct DevicePluginConfigStore: DevicePluginConfigStorePort, Sendable {
    private let configDirectory: URL

    public init(configDirectory: URL? = nil) {
        self.configDirectory = configDirectory ?? DevicePluginPaths.configDirectoryURL()
    }

    public func load(pluginID: String) async throws(DevicePluginConfigStoreError) -> [String: DevicePluginConfigValue]? {
        let fileURL = fileURL(pluginID: pluginID)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let data = try? Data(contentsOf: fileURL),
              let values = try? JSONDecoder().decode([String: DevicePluginConfigValue].self, from: data) else {
            // On decode failure the underlying error is not passed through: a DecodingError description may carry the decoding context,
            // and secret values must not enter the error chain.
            throw .unreadable("config file for plugin \(pluginID) is not a values object")
        }
        return values
    }

    public func save(pluginID: String, values: [String: DevicePluginConfigValue]) async throws(DevicePluginConfigStoreError) {
        let fileURL = fileURL(pluginID: pluginID)
        do {
            try FileManager.default.createDirectory(
                at: configDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(values)
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            throw .unwritable(String(describing: error))
        }
    }

    public func fileURL(pluginID: String) -> URL {
        configDirectory.appendingPathComponent("\(pluginID).json", isDirectory: false)
    }
}
