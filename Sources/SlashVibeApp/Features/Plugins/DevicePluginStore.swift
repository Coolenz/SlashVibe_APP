import Foundation
import SlashVibeApplication
import SlashVibeDomain

/// Plugin state read by the sidebar and plugin pages: a resident subscription to coordinator snapshots (enable/disable, connection, badge all reflected live),
/// after each snapshot the coordinator's runtime facts (run start, crash restart count) are fetched again, and the two are published together;
/// the display source has a separate resident subscription — the source of truth is in the screen display service, and this class only does UI projection and does not assemble display facts from plugin snapshots.
@MainActor
final class DevicePluginStore: ObservableObject {
    struct State: Equatable {
        var plugins: [DevicePluginStatus] = []
        var runtime = DevicePluginCoordinator.RuntimeInfo()
        /// Display source state; nil before the subscription is established.
        var display: DevicePluginDisplayState? = nil
    }

    @Published private(set) var state = State()

    var plugins: [DevicePluginStatus] { state.plugins }

    let coordinator: DevicePluginCoordinator
    private var snapshotTask: Task<Void, Never>?
    private var displayTask: Task<Void, Never>?

    init(coordinator: DevicePluginCoordinator, display: DevicePluginDisplayCoordinator) {
        self.coordinator = coordinator
        snapshotTask = Task { [weak self] in
            let stream = await coordinator.makeSnapshotStream()
            for await snapshot in stream {
                let runtime = await coordinator.runtimeInfo()
                guard let self else { return }
                var next = self.state
                next.plugins = snapshot.plugins
                next.runtime = runtime
                if next != self.state { self.state = next }
            }
        }
        displayTask = Task { [weak self] in
            let stream = await display.makeStateStream()
            for await displayState in stream {
                guard let self else { return }
                var next = self.state
                next.display = displayState
                if next != self.state { self.state = next }
            }
        }
    }

    deinit {
        snapshotTask?.cancel()
        displayTask?.cancel()
    }

    /// Plugins that are enabled and declare an in-app page, sorted by name; disabling removes one from the sidebar and plugin page routes.
    var pagePlugins: [DevicePluginStatus] { DevicePluginStatus.pageEntries(plugins) }

    func status(_ id: String?) -> DevicePluginStatus? {
        id.flatMap { id in plugins.first { $0.manifest.id == id } }
    }

    func runningSince(_ id: String) -> Date? { state.runtime.runningSince[id] }

    func crashRestarts(_ id: String) -> Int { state.runtime.crashRestarts[id] ?? 0 }

    /// The source displayed on the screen of the current device endpoint (real or simulated device), published by the screen display service;
    /// nil = no ready endpoint, or the endpoint's display surface reports a channel but it has not been read yet.
    var shownSource: DisplayOrigin? { state.display?.shown }

    /// The plugin currently holding the inspection surface (in-host preview); nil when there is no live session.
    var logicalHolder: String? { state.display?.logicalHolder }

    /// The plugin currently displayed on the current device endpoint's screen: the plugin draws it itself, or the host displays its name picture.
    func isOnDevice(_ id: String) -> Bool {
        switch shownSource {
        case .plugin(let holder), .nameCard(let holder):
            return holder == id
        case .builtin, nil:
            return false
        }
    }
}
