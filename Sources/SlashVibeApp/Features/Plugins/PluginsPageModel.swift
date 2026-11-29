import AppKit
import Foundation
import SlashVibeApplication
import SlashVibeDomain

/// Read model of the main UI "Plugins" page: the config declarations and effective values are pulled once, and the runtime phase is observed
/// resident through the snapshot stream (host startup auto-launch, enable/disable, crash backoff, reconnect are all reflected live). Each config change goes through the
/// coordinator and is written field by field to the managed file; the write-failure state is recorded by the form itself (`PluginConfigForm`).
@MainActor
final class PluginsPageModel: ObservableObject {
    /// One-shot feedback for a successful install/uninstall operation (with the plugin name); failures go to the error floating window.
    enum PackageFeedback: Equatable {
        case installed(String)
        case exported(String)
    }

    @Published private(set) var plugins: [DevicePluginConfigInput] = []
    @Published private(set) var phases: [String: DevicePluginProcessPhase] = [:]
    /// Startup-time engine diagnostics (BYOR): id → structured issue, refreshed with snapshots; cleared once the environment is fixed and
    /// "Restart plugin" is clicked.
    @Published private(set) var engineIssues: [String: DevicePluginEngineIssue] = [:]
    /// The enabled-state file cannot be read: no plugin was auto-launched this run.
    @Published private(set) var enablementLoadFailed = false
    /// Plugins currently subscribed to the microphone and their selected sources (plugin-link-v1 "Audio channels").
    @Published private(set) var micListeners: [DeviceMicListener] = []
    @Published private(set) var packageFeedback: PackageFeedback?
    /// An imported plugin with the same id as an installed one: waiting for the user to confirm replacement (installed, pending import).
    @Published private(set) var pendingReplace: (installed: DevicePluginManifest, incoming: DevicePluginManifest)?
    private var replaceDecision: CheckedContinuation<Bool, Never>?
    @Published private(set) var importing = false
    /// Directories that failed in the most recent scan (the only error surface for the paste-drop path).
    @Published private(set) var scanFailures: [DevicePluginScanFailure] = []
    /// Per-plugin process resource readings (docs/modules/PluginHost/overview.md "Plugin management page"):
    /// refreshed per beat while the page is visible, keyed by plugin id; when there is no reading (first beat, unreadable, a speech recognition plugin has no process)
    /// it is absent from the table or the reading is nil, and the display always treats it as "—".
    @Published private(set) var resourceUsage: [String: DevicePluginResourceReading] = [:]

    private let coordinator: DevicePluginCoordinator
    private let micAccess: DeviceMicAccessCoordinator
    private let notices: NoticeCenter
    private let resources: DevicePluginResourceUsageTracker
    private var snapshotTask: Task<Void, Never>?
    private var micTask: Task<Void, Never>?

    init(coordinator: DevicePluginCoordinator, micAccess: DeviceMicAccessCoordinator, notices: NoticeCenter,
         resources: DevicePluginResourceUsageTracker) {
        self.coordinator = coordinator
        self.micAccess = micAccess
        self.notices = notices
        self.resources = resources
    }

    deinit {
        snapshotTask?.cancel()
        micTask?.cancel()
    }

    func load() async {
        plugins = await coordinator.configInputs()
        // First-launch race fallback: when the page opens before the coordinator scan, wait for the first snapshot (start's tail end always
        // publishes) and pull again. Phase observation and the fallback share the same stream, one subscription covering everything; per iteration, weak
        // reference to self, so it can be released when the page leaves.
        snapshotTask?.cancel()
        let coordinator = self.coordinator
        snapshotTask = Task { [weak self] in
            let stream = await coordinator.makeSnapshotStream()
            for await snapshot in stream {
                guard let self else { return }
                self.apply(snapshot)
                if self.plugins.isEmpty {
                    self.plugins = await coordinator.configInputs()
                }
            }
        }
        micTask?.cancel()
        let micAccess = self.micAccess
        micTask = Task { [weak self] in
            let stream = await micAccess.makeSnapshotStream()
            for await snapshot in stream {
                guard let self else { return }
                self.micListeners = snapshot.listeners
            }
        }
    }

    /// One beat of resource sampling: fetch the pid table now (independent of the snapshot publish moment) and hand it to the differ, and the readings are
    /// replaced and published as a whole. Driven by the page `.task` loop every 2 seconds and stops when the page leaves.
    func refreshResources() async {
        let pids = await coordinator.currentPids()
        resourceUsage = await resources.sample(pids: pids)
    }

    private func apply(_ snapshot: DevicePluginSnapshot) {
        var next: [String: DevicePluginProcessPhase] = [:]
        var issues: [String: DevicePluginEngineIssue] = [:]
        for status in snapshot.plugins {
            next[status.manifest.id] = status.process
            if let issue = status.engineIssue {
                issues[status.manifest.id] = issue
            }
        }
        phases = next
        engineIssues = issues
        enablementLoadFailed = snapshot.enablementLoadFailed
        scanFailures = snapshot.scanFailures
    }

    /// When persisting the enabled state fails the plugin is left unchanged, the switch reverts, and the reason goes to the error floating window.
    func enable(pluginID: String) async {
        await setEnabled(pluginID, true)
    }

    func disable(pluginID: String) async {
        await setEnabled(pluginID, false)
    }

    private func setEnabled(_ pluginID: String, _ enabled: Bool) async {
        do {
            if enabled {
                try await coordinator.enablePlugin(pluginID: pluginID)
            } else {
                try await coordinator.disablePlugin(pluginID: pluginID)
            }
        } catch {
            postActionFailure(
                title: L10n.Notices.Plugin.enableSaveFailedTitle,
                body: L10n.Notices.Plugin.enableSaveFailedBody,
                detail: String(describing: error),
                actions: [NoticeCenter.Action(title: L10n.Notices.Action.retry, isPrimary: true) { [weak self] in
                    Task { await self?.setEnabled(pluginID, enabled) }
                }])
        }
    }

    /// Writes a single field to the managed file; after persisting the read model is pulled again, so what the control shows is the value in the file.
    /// Returns whether the write succeeded.
    func setConfigValue(pluginID: String, key: String, value: DevicePluginConfigValue) async -> Bool {
        do {
            try await coordinator.setConfigValue(pluginID: pluginID, key: key, value: value)
        } catch {
            return false
        }
        plugins = await coordinator.configInputs()
        return true
    }

    func restart(pluginID: String) async {
        await coordinator.restartPlugin(pluginID: pluginID)
    }

    // MARK: - Asset package install/uninstall

    /// Import an asset package: import verifies only the package itself, and success or failure is fed back once here; after success the form read model is pulled again
    /// (the new plugin enters the list, and the snapshot stream then brings out the phase).
    func importPackage(from archiveURL: URL) async {
        importing = true
        defer { importing = false }
        do {
            let confirm: @Sendable (DevicePluginManifest, DevicePluginManifest) async -> Bool = { [weak self] installed, incoming in
                await self?.askToReplace(installed, incoming) ?? false
            }
            guard let pluginID = try await coordinator.installPackage(archiveURL: archiveURL, confirmReplace: confirm) else {
                return
            }
            plugins = await coordinator.configInputs()
            let name = plugins.first { $0.pluginID == pluginID }?.displayName ?? pluginID
            packageFeedback = .installed(name)
        } catch {
            let (body, detail) = Self.importFailureText(for: error)
            postActionFailure(title: L10n.Notices.Plugin.importFailedTitle, body: body, detail: detail)
        }
    }

    private func askToReplace(_ installed: DevicePluginManifest, _ incoming: DevicePluginManifest) async -> Bool {
        await withCheckedContinuation { continuation in
            replaceDecision?.resume(returning: false)
            replaceDecision = continuation
            pendingReplace = (installed, incoming)
        }
    }

    func resolveReplace(_ confirmed: Bool) {
        pendingReplace = nil
        replaceDecision?.resume(returning: confirmed)
        replaceDecision = nil
    }

    func uninstall(pluginID: String) async {
        do {
            try await coordinator.uninstallPlugin(pluginID: pluginID)
            plugins = await coordinator.configInputs()
            packageFeedback = nil
        } catch {
            let name = plugins.first { $0.pluginID == pluginID }?.displayName ?? pluginID
            let coordinator = self.coordinator
            postActionFailure(
                title: L10n.Notices.Plugin.uninstallFailedTitle(name),
                body: L10n.Notices.Plugin.uninstallFailedBody,
                detail: String(describing: error),
                actions: [NoticeCenter.Action(title: L10n.Notices.Action.showInFinder) {
                    Task { @MainActor in
                        guard let directory = await coordinator.pluginDirectory(pluginID) else { return }
                        NSWorkspace.shared.activateFileViewerSelecting([directory])
                    }
                }])
        }
    }

    func clearPackageFeedback() {
        packageFeedback = nil
    }

    /// Export the plugin's own assets as a zip (managed config and secrets do not go with the package).
    func export(pluginID: String, to destinationURL: URL) async {
        do {
            try await coordinator.exportPlugin(pluginID: pluginID, to: destinationURL)
            let name = plugins.first { $0.pluginID == pluginID }?.displayName ?? pluginID
            packageFeedback = .exported(name)
        } catch {
            let name = plugins.first { $0.pluginID == pluginID }?.displayName ?? pluginID
            postActionFailure(title: L10n.Notices.Plugin.exportFailedTitle(name),
                              body: L10n.Notices.Plugin.exportFailedBody,
                              detail: String(describing: error))
        }
    }

    /// One-shot operation failure: not tied to a source page (it was clicked on this very page) and always pops up.
    private func postActionFailure(title: String, body: String, detail: String?, actions: [NoticeCenter.Action] = []) {
        notices.post(key: "plugin.action.\(UUID().uuidString)", page: "",
                     NoticeCenter.Content(level: .error, icon: .asset("V2Grid"),
                                          sourceName: L10n.Notices.Plugin.kind, sourceKind: L10n.Notices.Plugin.kind,
                                          title: title, body: body, technicalDetail: detail, actions: actions))
    }

    /// Import surface error → user copy and technical details: problems with the package itself state that the author must fix them, and the raw reason goes into technical details;
    /// environment-related problems are not in this category (the import gate does not check the environment; the startup-time diagnostics surface handles them).
    private static func importFailureText(for error: any Error) -> (body: String, detail: String?) {
        switch error as? DevicePluginInstallError {
        case .archiveUnreadable:
            (L10n.Notices.Plugin.importFailedArchive, nil)
        case .invalidStructure(let detail):
            (L10n.Notices.Plugin.importFailedStructure, detail)
        case .invalidManifest(let detail):
            (L10n.Notices.Plugin.importFailedManifest, String(describing: detail))
        case .installFailed(let detail):
            (L10n.Notices.Plugin.importFailedOther, detail)
        case nil:
            (L10n.Notices.Plugin.importFailedOther, String(describing: error))
        }
    }
}
