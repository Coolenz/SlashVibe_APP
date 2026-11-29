import Foundation
import SlashVibeApplication
import SlashVibeDomain

/// Read model of the configuration form for the speech recognition plugin selected in Settings › Voice: the same coordinator and the same managed config as plugin management,
/// and each time the snapshot changes (import, replace, enable/disable) the form read model is fetched again.
@MainActor
final class SpeechPluginConfigModel: ObservableObject {
    @Published private(set) var inputs: [String: DevicePluginConfigInput] = [:]

    private let coordinator: DevicePluginCoordinator
    private var task: Task<Void, Never>?

    init(coordinator: DevicePluginCoordinator) {
        self.coordinator = coordinator
    }

    deinit { task?.cancel() }

    func load() {
        guard task == nil else { return }
        let coordinator = coordinator
        task = Task { [weak self] in
            await self?.reload()
            let stream = await coordinator.makeSnapshotStream()
            for await _ in stream {
                await self?.reload()
            }
        }
    }

    func setConfigValue(pluginID: String, key: String, value: DevicePluginConfigValue) async -> Bool {
        do {
            try await coordinator.setConfigValue(pluginID: pluginID, key: key, value: value)
        } catch {
            return false
        }
        await reload()
        return true
    }

    private func reload() async {
        let next = Dictionary(uniqueKeysWithValues: await coordinator.configInputs().map { ($0.pluginID, $0) })
        if next != inputs { inputs = next }
    }
}
