import Foundation

/// Plugin enablement state hosting port (plugin-package-v1 "Enablement state"): records only disabled plugin ids,
/// a plugin not in the list is enabled. Fresh install and same-id replacement do not write the file; enable, disable and uninstall rewrite the list.
public protocol DevicePluginEnablementStorePort: Sendable {
    /// Disabled plugin ids; an empty set when the file does not exist (all enabled).
    func loadDisabledPluginIDs() async throws(DevicePluginEnablementStoreError) -> Set<String>
    /// Atomically rewrites the whole list.
    func saveDisabledPluginIDs(_ pluginIDs: Set<String>) async throws(DevicePluginEnablementStoreError)
}

public enum DevicePluginEnablementStoreError: Error, Sendable, Equatable {
    case unreadable(String)
    case unwritable(String)
}
