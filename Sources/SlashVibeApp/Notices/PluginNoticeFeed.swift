import AppKit
import SlashVibeApplication
import SlashVibeDomain

/// Plugin errors go to the floating window: subscribe to plugin snapshots and compare failure causes per plugin -- pop up when new or the cause changes,
/// and show "Recovered" when it returns to running (and had been shown before). The enablement state file and scan failures are judged on the snapshot as a whole.
/// Cause and fix are written for the user; raw details are in technical details and the plugin output log (host-side events are written by process management).
@MainActor
final class PluginNoticeFeed {
    private let center: NoticeCenter
    private let coordinator: DevicePluginCoordinator
    private var task: Task<Void, Never>?
    private var protocolTask: Task<Void, Never>?
    private var latestStatuses: [String: DevicePluginStatus] = [:]
    /// Read entry for the developer mode switch: wired to the preference store by the composition root; treated as off until wired.
    var isDeveloperMode: () -> Bool = { false }
    /// The failure keys currently registered for each plugin.
    private var failureKeys: [String: String] = [:]
    /// Plugins that showed a failure and are waiting to actually run before showing "Recovered".
    private var awaitingRecovery: Set<String> = []
    private var scanFailureKeys: Set<String> = []
    private var configFailureKeys: Set<String> = []
    private var enablementKeyPosted = false
    private var serviceDownPosted = false

    private static let launchGroup = "plugin.launchFailed"

    init(center: NoticeCenter, coordinator: DevicePluginCoordinator) {
        self.center = center
        self.coordinator = coordinator
        task = Task { [weak self] in
            let stream = await coordinator.makeSnapshotStream()
            for await snapshot in stream {
                self?.apply(snapshot)
            }
        }
        protocolTask = Task { [weak self] in
            let stream = await coordinator.makeProtocolErrorStream()
            for await error in stream {
                self?.applyProtocolError(error)
            }
        }
    }

    deinit {
        task?.cancel()
        protocolTask?.cancel()
    }

    /// Protocol errors are for plugin authors: shown only in developer mode, at most once per minute for the same error of the same plugin;
    /// the raw text is also written to the plugin output log (written by orchestration).
    private func applyProtocolError(_ error: DevicePluginProtocolError) {
        guard isDeveloperMode() else { return }
        let minute = Int(Date().timeIntervalSince1970 / 60)
        let status = latestStatuses[error.pluginID]
        let icon: NoticeCenter.Icon = status.map { .plugin($0) } ?? .asset("V2Grid")
        var content = NoticeCenter.Content(
            level: .warning, icon: icon,
            sourceName: status?.manifest.displayName ?? error.pluginID, sourceKind: L10n.Notices.Plugin.kind,
            title: L10n.Notices.Plugin.protocolErrorTitle, body: L10n.Notices.Plugin.protocolErrorBody,
            technicalDetail: error.detail)
        content.isDeveloperDetail = true
        center.post(key: "plugin.\(error.pluginID).protocol.\(error.detail).\(minute)", page: "", content)
    }

    private func apply(_ snapshot: DevicePluginSnapshot) {
        latestStatuses = Dictionary(snapshot.plugins.map { ($0.manifest.id, $0) }, uniquingKeysWith: { first, _ in first })
        for status in snapshot.plugins {
            applyPlugin(status)
        }
        let present = Set(snapshot.plugins.map(\.manifest.id))
        for id in failureKeys.keys where !present.contains(id) {
            center.resolve(failureKeys.removeValue(forKey: id)!)
            awaitingRecovery.remove(id)
        }
        applyEnablement(snapshot.enablementLoadFailed)
        applyScanFailures(snapshot.scanFailures)
        let statuses = Dictionary(snapshot.plugins.map { ($0.manifest.id, $0) }, uniquingKeysWith: { first, _ in first })
        Task { [weak self, coordinator] in
            let inputs = await coordinator.configInputs()
            self?.applyConfigFailures(inputs, statuses: statuses)
        }
    }

    /// The config file cannot be read: defaults are used instead, the next change overwrites the original file; what the plugin itself reads is still the broken file.
    private func applyConfigFailures(_ inputs: [DevicePluginConfigInput], statuses: [String: DevicePluginStatus]) {
        let failed = inputs.filter(\.configLoadFailed)
        let current = Set(failed.map { "plugin.\($0.pluginID).configUnreadable" })
        for key in configFailureKeys.subtracting(current) {
            center.resolve(key)
        }
        for input in failed where !configFailureKeys.contains("plugin.\(input.pluginID).configUnreadable") {
            let icon: NoticeCenter.Icon = statuses[input.pluginID].map { .plugin($0) } ?? .asset("V2Grid")
            center.post(key: "plugin.\(input.pluginID).configUnreadable", page: NoticePage.plugins,
                        NoticeCenter.Content(level: .warning, icon: icon,
                                             sourceName: input.displayName, sourceKind: L10n.Notices.Plugin.kind,
                                             title: L10n.Notices.Plugin.configUnreadableTitle,
                                             body: L10n.Notices.Plugin.configUnreadableBody,
                                             actions: [NoticeCenter.Action(title: L10n.Notices.Action.view) {
                                                 Self.openPluginsPage()
                                             }]))
        }
        configFailureKeys = current
    }

    private func applyPlugin(_ status: DevicePluginStatus) {
        let id = status.manifest.id
        if status.process == .launchFailed, let failure = status.failure {
            if failure == .serviceUnavailable {
                postServiceDownOnce()
                return
            }
            let key = "plugin.\(id).\(Self.keySuffix(failure))"
            guard failureKeys[id] != key else { return }
            if let old = failureKeys[id] { center.resolve(old) }
            failureKeys[id] = key
            awaitingRecovery.remove(id)
            center.post(key: key, group: Self.launchGroup, page: NoticePage.plugins, content(for: status, failure))
            return
        }
        if let old = failureKeys.removeValue(forKey: id), center.resolve(old) {
            awaitingRecovery.insert(id)
        }
        if status.process == .running, awaitingRecovery.remove(id) != nil {
            center.post(key: "plugin.\(id).recovered.\(UUID().uuidString)", page: NoticePage.plugins,
                        dropsWhenHidden: true,
                        NoticeCenter.Content(level: .recovered, icon: .plugin(status),
                                             sourceName: status.manifest.displayName,
                                             sourceKind: L10n.Notices.Plugin.kind,
                                             title: L10n.Notices.Plugin.recovered))
        } else if status.process == .disabled {
            awaitingRecovery.remove(id)
        }
    }

    private func content(for status: DevicePluginStatus, _ failure: DevicePluginLaunchFailure) -> NoticeCenter.Content {
        let id = status.manifest.id
        var content = NoticeCenter.Content(
            level: .error, icon: .plugin(status),
            sourceName: status.manifest.displayName, sourceKind: L10n.Notices.Plugin.kind,
            title: "", groupSummary: groupSummary)
        let restart = NoticeCenter.Action(title: L10n.Notices.Action.restart, isPrimary: true) { [coordinator] in
            Task { await coordinator.restartPlugin(pluginID: id) }
        }
        let view = NoticeCenter.Action(title: L10n.Notices.Action.view) { Self.openPluginsPage() }
        let text = PluginFailureCopy.text(failure)
        content.title = text.title
        content.body = text.body
        switch failure {
        case .engineNotReady(let issue):
            content.technicalDetail = "\(issue)"
            let hint = PluginEngineText.installCommand(issue.requirement.kind)
            content.actions = [
                NoticeCenter.Action(title: L10n.Notices.Action.copyInstallCommand, isCopy: true) { Self.copy(hint) },
                restart,
            ]
        case .spawnFailed:
            content.actions = [view, restart]
        case .crashLoop:
            content.level = .warning
            content.actions = [view, copyLog(status)]
        case .notReady:
            content.actions = [copyLog(status), restart]
        case .serviceUnavailable:
            break
        }
        return content
    }

    private var groupSummary: NoticeCenter.GroupSummary {
        NoticeCenter.GroupSummary(
            title: { L10n.Notices.Plugin.groupLaunchFailed($0) },
            actions: [NoticeCenter.Action(title: L10n.Notices.Action.view, isPrimary: true) { Self.openPluginsPage() }])
    }

    /// Copies the log for the user to send to the plugin author: plugin identifier, version and recent output (including host-side events).
    private func copyLog(_ status: DevicePluginStatus) -> NoticeCenter.Action {
        NoticeCenter.Action(title: L10n.Notices.Action.copyLog, isCopy: true) { [coordinator] in
            Task { @MainActor in
                let lines = await coordinator.pluginLogLines(for: status.manifest.id).suffix(200)
                let header = "\(status.manifest.id) \(status.manifest.version)"
                Self.copy(([header] + lines.map(\.text)).joined(separator: "\n"))
            }
        }
    }

    private func postServiceDownOnce() {
        guard !serviceDownPosted else { return }
        serviceDownPosted = true
        center.post(key: "plugin.service.down", page: NoticePage.plugins,
                    NoticeCenter.Content(level: .error, icon: .asset("V2Grid"),
                                         sourceName: L10n.Notices.Plugin.kind, sourceKind: L10n.Notices.Plugin.kind,
                                         title: L10n.Notices.Plugin.serviceDownTitle,
                                         body: L10n.Notices.Plugin.serviceDownBody))
    }

    private func applyEnablement(_ failed: Bool) {
        let key = "plugin.enablement.unreadable"
        if failed, !enablementKeyPosted {
            enablementKeyPosted = true
            center.post(key: key, page: NoticePage.plugins,
                        NoticeCenter.Content(level: .warning, icon: .asset("V2Grid"),
                                             sourceName: L10n.Notices.Plugin.kind, sourceKind: L10n.Notices.Plugin.kind,
                                             title: L10n.Notices.Plugin.enablementUnreadableTitle,
                                             body: L10n.Notices.Plugin.enablementUnreadableBody,
                                             actions: [NoticeCenter.Action(title: L10n.Notices.Action.view) {
                                                 Self.openPluginsPage()
                                             }]))
        } else if !failed, enablementKeyPosted {
            enablementKeyPosted = false
            center.resolve(key)
        }
    }

    private func applyScanFailures(_ failures: [DevicePluginScanFailure]) {
        let current = Set(failures.map { "plugin.scan.\($0.directoryName)" })
        for key in scanFailureKeys.subtracting(current) {
            center.resolve(key)
        }
        for failure in failures where !scanFailureKeys.contains("plugin.scan.\(failure.directoryName)") {
            center.post(key: "plugin.scan.\(failure.directoryName)", page: NoticePage.plugins,
                        NoticeCenter.Content(level: .warning, icon: .asset("V2Grid"),
                                             sourceName: failure.directoryName, sourceKind: L10n.Notices.Plugin.kind,
                                             title: L10n.Notices.Plugin.scanFailedTitle(failure.directoryName),
                                             body: L10n.Notices.Plugin.scanFailedBody,
                                             technicalDetail: failure.reason))
        }
        scanFailureKeys = current
    }

    private static func keySuffix(_ failure: DevicePluginLaunchFailure) -> String {
        switch failure {
        case .spawnFailed: "spawnFailed"
        case .engineNotReady(.notFound): "engineMissing"
        case .engineNotReady(.versionUnmet): "engineOutdated"
        case .crashLoop: "crashLoop"
        case .notReady: "notReady"
        case .serviceUnavailable: "serviceUnavailable"
        }
    }

    private static func openPluginsPage() {
        AppMenuNavigation.shared.destination = .page(.plugins)
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Display text and install command of an engine requirement: shared by the plugin management page and floating notices.
enum PluginEngineText {
    static func name(_ kind: DevicePluginEngineKind) -> String {
        switch kind {
        case .node: "Node.js"
        case .python: "Python"
        }
    }

    static func requirement(_ requirement: DevicePluginEngineRequirement) -> String {
        guard let minimum = requirement.minimumVersion else { return name(requirement.kind) }
        return "\(name(requirement.kind)) ≥\(minimum)"
    }

    static func installCommand(_ kind: DevicePluginEngineKind) -> String {
        switch kind {
        case .node: "brew install node"
        case .python: "brew install python"
        }
    }
}

private extension DevicePluginEngineIssue {
    var requirement: DevicePluginEngineRequirement {
        switch self {
        case .notFound(let requirement), .versionUnmet(let requirement, _): requirement
        }
    }
}

/// Conclusion and fix for launch failures: floating notices and the inline explanation at the top of plugin details use the same wording.
enum PluginFailureCopy {
    /// Short cause after the list status row.
    static func reason(_ failure: DevicePluginLaunchFailure) -> String {
        switch failure {
        case .engineNotReady(let issue): L10n.Notices.Plugin.reasonEngine(PluginEngineText.requirement(issue.requirement))
        case .spawnFailed: L10n.Notices.Plugin.reasonSpawn
        case .crashLoop(let crashes): L10n.Notices.Plugin.reasonCrashLoop(crashes)
        case .notReady: L10n.Notices.Plugin.reasonNotReady
        case .serviceUnavailable: L10n.Notices.Plugin.reasonService
        }
    }

    static func text(_ failure: DevicePluginLaunchFailure) -> (title: String, body: String) {
        switch failure {
        case .engineNotReady(let issue):
            let requirement = issue.requirement
            let title = L10n.Notices.Plugin.engineMissingTitle(PluginEngineText.requirement(requirement))
            switch issue {
            case .notFound:
                return (title, L10n.Notices.Plugin.engineMissingBody(PluginEngineText.name(requirement.kind)))
            case .versionUnmet(_, let found):
                return (title, L10n.Notices.Plugin.engineOutdatedBody(PluginEngineText.name(requirement.kind), found))
            }
        case .spawnFailed:
            return (L10n.Notices.Plugin.spawnFailedTitle, L10n.Notices.Plugin.spawnFailedBody)
        case .crashLoop(let crashes):
            return (L10n.Notices.Plugin.crashLoopTitle, L10n.Notices.Plugin.crashLoopBody(crashes))
        case .notReady(let seconds):
            return (L10n.Notices.Plugin.notReadyTitle, L10n.Notices.Plugin.notReadyBody(Int(seconds)))
        case .serviceUnavailable:
            return (L10n.Notices.Plugin.serviceDownTitle, L10n.Notices.Plugin.serviceDownBody)
        }
    }
}
