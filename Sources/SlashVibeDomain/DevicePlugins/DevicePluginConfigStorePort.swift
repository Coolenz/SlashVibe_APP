import Foundation

/// Plugin config hosting port (ADR 0007 decision 4 -- source of truth belongs to the host, isolated per plugin, protected file
/// storage, secrets and config in the same file and the same injection path). File content is the effective values (defaults already merged),
/// `fileURL` is for launch injection to derive paths, no I/O.
/// Error detail must not carry config values -- secrets share the file with config, and the log surface only sees the plugin id and key name.
public protocol DevicePluginConfigStorePort: Sendable {
    /// Missing file returns nil (first launch, not yet materialized); undecodable means hosted-side data corruption, the error is thrown and the
    /// caller decides the fallback (the coordinator treats it as no value and rewrites with defaults).
    func load(pluginID: String) async throws(DevicePluginConfigStoreError) -> [String: DevicePluginConfigValue]?
    func save(pluginID: String, values: [String: DevicePluginConfigValue]) async throws(DevicePluginConfigStoreError)
    func fileURL(pluginID: String) -> URL
}

public enum DevicePluginConfigStoreError: Error, Sendable, Equatable {
    case unreadable(String)
    case unwritable(String)
}

/// Classification of validation and persistence failures for single-field writes; reason carries no config value (secrets are not logged).
public enum DevicePluginConfigSaveError: Error, Sendable, Equatable {
    case unknownPlugin
    case invalidField(key: String, reason: String)
    case store(DevicePluginConfigStoreError)
}
