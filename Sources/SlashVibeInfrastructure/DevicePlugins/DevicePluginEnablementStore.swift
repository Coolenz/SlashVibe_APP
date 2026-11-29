import Foundation
import SlashVibeDomain

/// Plugin enablement state hosting: one JSON file records the disabled plugin ids,
/// `{"disabled": ["<plugin-id>", …]}` (plugin-package-v1 "Enablement state"). The file is atomically
/// rewritten only when the list changes; its content contains no secrets, so no restricted permissions are set.
public struct DevicePluginEnablementStore: DevicePluginEnablementStorePort, Sendable {
    private struct State: Codable {
        var disabled: [String]
    }

    private let fileURL: URL

    /// fileURL defaults to `~/.slashvibe/plugin-state.json` (DevicePluginPaths); tests
    /// inject a temporary path and do not touch the real home.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? DevicePluginPaths.pluginStateFileURL()
    }

    public func loadDisabledPluginIDs() async throws(DevicePluginEnablementStoreError) -> Set<String> {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(State.self, from: data)
        else {
            throw .unreadable("plugin state file is not a {\"disabled\": [...]} object")
        }
        return Set(state.disabled)
    }

    public func saveDisabledPluginIDs(_ pluginIDs: Set<String>) async throws(DevicePluginEnablementStoreError) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(State(disabled: pluginIDs.sorted()))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw .unwritable(String(describing: error))
        }
    }
}
