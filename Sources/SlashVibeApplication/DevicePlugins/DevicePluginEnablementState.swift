import Foundation

/// Runtime source of truth for plugin enablement state: the ids of disabled plugins; a plugin not on the list is enabled.
/// There is only this one copy of the enablement state in memory: assets and config are the sole writer (it changes only after a successful write to disk), and orchestration and
/// process management read it synchronously via `DevicePluginAssetCoordinator.isEnabled`, keeping no copies of their own.
/// Uses a lock instead of actor isolation: process management reads it in the synchronous section of transitions and phase derivation and cannot wait for an actor hop.
final class DevicePluginEnablementState: @unchecked Sendable {
    private let lock = NSLock()
    private var disabledPluginIDs: Set<String> = []

    var disabled: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return disabledPluginIDs
    }

    func isDisabled(_ pluginID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return disabledPluginIDs.contains(pluginID)
    }

    func replace(with pluginIDs: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        disabledPluginIDs = pluginIDs
    }
}
