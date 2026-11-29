import AppKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain

/// Read model of the plugin log overlay: first build the change stream and then pull the full buffer (changes serve only as a wake-up signal, and changes between the two
/// actions are caught by bufferingNewest(1)); high-frequency output is merged into one pull-and-publish every 0.2s,
/// to avoid driving SwiftUI layout line by line. Closing the overlay cancels the subscription.
@MainActor
final class PluginLogModel: ObservableObject {
    @Published private(set) var lines: [DevicePluginLogLine] = []
    /// Follow the tail: turn off when scrolling back, to stop auto-scrolling to the bottom.
    @Published var followsTail = true
    @Published private(set) var copied = false

    private let coordinator: DevicePluginCoordinator
    let pluginID: String
    /// Overlay title (the plugin's displayName), fixed once with the model.
    let title: String
    private var changeTask: Task<Void, Never>?
    private var coalesceTask: Task<Void, Never>?

    init(coordinator: DevicePluginCoordinator, pluginID: String, title: String) {
        self.coordinator = coordinator
        self.pluginID = pluginID
        self.title = title
    }

    deinit {
        changeTask?.cancel()
        coalesceTask?.cancel()
    }

    func load() async {
        let coordinator = self.coordinator
        let stream = await coordinator.makeLogChangeStream()
        lines = await coordinator.pluginLogLines(for: pluginID)
        changeTask?.cancel()
        changeTask = Task { [weak self] in
            for await _ in stream {
                self?.scheduleReload()
            }
        }
    }

    private func scheduleReload() {
        guard coalesceTask == nil else { return }
        coalesceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.2))
            guard let self else { return }
            self.coalesceTask = nil
            self.lines = await self.coordinator.pluginLogLines(for: self.pluginID)
        }
    }

    /// Clears only the buffer and does not touch the process; new output after clearing enters the buffer as usual.
    func clear() async {
        await coordinator.clearPluginLogLines(for: pluginID)
    }

    func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.map(\.text).joined(separator: "\n"), forType: .string)
        copied = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.copied = false
        }
    }
}
