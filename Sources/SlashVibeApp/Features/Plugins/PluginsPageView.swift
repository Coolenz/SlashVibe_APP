import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI
import UniformTypeIdentifiers

/// Main UI "Plugin Management" (final v133 section 2): on the left the process table (status, CPU, memory, uptime, enable, total),
/// on the right the details of the selected plugin (device screen preview, with three tabs Overview / Settings / Output).
///
/// - The switch on each row = enable / disable (ADR 0007 decision 7): enabled plugins are launched with host startup and stay resident; disabled plugins are stopped and
///   recorded in the enabled-state file, so they also stay disabled the next time the app starts. A plugin that failed to start is still in the enabled state, and "Restart plugin" is its retry entry.
/// - The install directory is scanned only at host startup: a directory dropped into the plugin folder appears only after restarting the app, and runtime installs go through "Import".
/// - CPU, memory: while this page is visible, running plugin processes are sampled every 2 seconds (proc_pid_rusage differencing,
///   docs/modules/PluginHost/overview.md "Plugin management page"); the first beat and unreadable cases show "—" (unreadable is not disguised as 0).
/// - Uptime, restart count: derived by `DevicePluginStore` from phase changes.
/// - Device screen preview: the frame the plugin most recently handed to the device link (`PluginScreenPreviewStore`); it is marked "Live" when the real device is displaying it or it is holding
///   the inspection surface. While the detail is open the host provides an inspection surface for this plugin — it does not compete with the device screen: when the real device shows another plugin,
///   the selected plugin still renders as usual and its picture goes only to the preview (plugin-link-v1 "Pixel-frame channel").
/// - The config form is rendered natively by the host (ADR 0007 decision 3); changes are written to the managed file immediately, and whether a running plugin follows is decided by the plugin itself
///   (plugin-link-v1 "Config injection and effect"). The fields title / version / author / description are the plugin author's copy and are not localized.
struct PluginsPageView: View {
    @ObserveDebugUIHotReload private var uiHotReload
    @Environment(\.locale) private var interfaceLocale
    @StateObject private var model: PluginsPageModel
    @ObservedObject private var store: DevicePluginStore
    @ObservedObject private var previews = PluginScreenPreviewStore.shared
    @EnvironmentObject private var appServices: AppServices
    private let coordinator: DevicePluginCoordinator
    let onOpenPage: (String) -> Void

    private enum DetailTab: Hashable { case overview, settings, output }

    @State private var detailTab = DetailTab.overview
    @State private var selectedID: String?
    /// Created when the log overlay opens, and set to nil to release when closed (the subscription is canceled with it).
    @State private var logModel: PluginLogModel?
    /// Read model of the "Output" tab: rebuilt following the selected plugin.
    @State private var outputModel: PluginLogModel?
    /// Plugin pending uninstall confirmation (id, display name): uninstall deletes three things — the install directory, the managed config, and the enabled-state record — and is not recoverable, so it goes through a confirmation dialog.
    @State private var pendingUninstall: (pluginID: String, displayName: String)?

    init(coordinator: DevicePluginCoordinator, micAccess: DeviceMicAccessCoordinator, store: DevicePluginStore,
         notices: NoticeCenter, resources: DevicePluginResourceUsageTracker,
         onOpenPage: @escaping (String) -> Void) {
        self.coordinator = coordinator
        self.store = store
        self.onOpenPage = onOpenPage
        _model = StateObject(wrappedValue: PluginsPageModel(coordinator: coordinator, micAccess: micAccess,
                                                            notices: notices, resources: resources))
    }

    var body: some View {
        ZStack {
            let _ = interfaceLocale
            PageContainer {
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(.bottom, Theme.Spacing.xxl)
                    feedbackRow
                    if model.plugins.isEmpty {
                        emptyState(title: AppCopy.pluginsEmptyTitle, body: AppCopy.pluginsEmptyBody)
                    } else {
                        installed
                    }
                }
            }
            if let logModel {
                PluginLogModal(model: logModel, onDismiss: { self.logModel = nil })
                    .transition(.opacity)
            }
            if let replace = model.pendingReplace {
                let older = replace.incoming.version.compare(replace.installed.version, options: .numeric) == .orderedAscending
                SVConfirmDialog(title: L10n.Notices.Plugin.replaceTitle(replace.installed.displayName),
                                message: older
                                    ? L10n.Notices.Plugin.replaceOlderMessage(replace.installed.version, replace.incoming.version)
                                    : L10n.Notices.Plugin.replaceMessage(replace.installed.version, replace.incoming.version),
                                confirm: L10n.Notices.Plugin.replaceConfirm, destructive: older,
                                onCancel: { model.resolveReplace(false) },
                                onConfirm: { model.resolveReplace(true) })
            }
            if let pending = pendingUninstall {
                SVConfirmDialog(title: CreatorCopy.pluginsUninstallConfirmTitle(pending.displayName),
                                message: CreatorCopy.pluginsUninstallConfirmMessage,
                                confirm: CreatorCopy.pluginsUninstallConfirmAction, destructive: true,
                                onCancel: { pendingUninstall = nil },
                                onConfirm: {
                                    let pluginID = pending.pluginID
                                    pendingUninstall = nil
                                    Task { await model.uninstall(pluginID: pluginID) }
                                })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Colors.mainBackground)
        .task {
            await model.load()
        }
        // While the management page is visible, plugin process resources are sampled every 2 seconds: .task starts and stops automatically as the page appears/disappears,
        // and nothing is sampled when nobody is watching.
        .task {
            while !Task.isCancelled {
                await model.refreshResources()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        // Whichever plugin the detail shows is the one a preview is requested for; switching the detail switches the preview target, and the preview is withdrawn when the page leaves.
        .task(id: selected?.pluginID) {
            await appServices.devicePluginDisplay.setPreviewedPlugin(selected?.pluginID)
        }
        .onAppear { previews.beginViewing() }
        .onDisappear {
            previews.endViewing()
            Task { await appServices.devicePluginDisplay.setPreviewedPlugin(nil) }
        }
    }

    #if DEBUG
    private static let sampleScreen = DevicePluginView.list(items: [
        .init(title: "Database migration", caption: "Error", tone: .error),
        .init(title: "Fix login", caption: "Waiting", tone: .warning),
        .init(title: "Refactor settings", caption: "Ready", tone: .accent),
        .init(title: "Weekly report", caption: "Working", tone: .normal),
    ], selected: 0)
    #endif

    // MARK: - Page header

    private var header: some View {
        HStack(alignment: .bottom, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(AppCopy.managePlugins)
                    .font(Typography.pageTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                deviceFactsLine.padding(.top, Theme.Spacing.xs)
            }
            Spacer(minLength: Theme.Spacing.md)
            SVOverlayButton(title: CreatorCopy.pluginsImport, kind: .page, icon: "V2Plus", disabled: model.importing) {
                chooseAndImportPackage()
            }
            SVMenuButton(accessibilityLabel: AppCopy.pluginsMore, width: nightScaled(220), edge: .trailing, sections: {
                [SVMenuSection(items: [
                    SVMenuItem(title: AppCopy.pluginsOpenFolder, icon: .asset("V2Folder")) { openPluginsFolder() },
                ])]
            }) {
                PluginMoreFace(page: true)
            }
            .fixedSize()
            .help(AppCopy.pluginsMore)
        }
    }

    /// The install/uninstall feedback, the explanation for an enabled-state file read failure, and the failed scan directories (the only error surface for the paste-drop path); no space is reserved when there are none.
    @ViewBuilder
    private var feedbackRow: some View {
        let feedback: (String, Bool)? = switch model.packageFeedback {
        case .installed(let name): (CreatorCopy.pluginsImportSucceeded(name), false)
        case .exported(let name): (CreatorCopy.pluginsExportSucceeded(name), false)
        case nil: nil
        }
        if feedback != nil || model.enablementLoadFailed {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                if let (text, isError) = feedback {
                    Text(text).font(Typography.caption())
                        .foregroundStyle(isError ? Theme.Colors.error : Theme.Colors.textMuted)
                }
                // When the enabled state cannot be read no plugin was auto-launched this run: the table is all "Disabled", and the reason is written here.
                if model.enablementLoadFailed {
                    Text(CreatorCopy.pluginsEnablementLoadFailed).font(Typography.caption())
                        .foregroundStyle(Theme.Colors.error)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, Theme.Spacing.md)
        }
        if !model.scanFailures.isEmpty {
            // A pasted-and-dropped directory has no import gate, so scan failure is its only error surface: directory names and reasons are listed one by one.
            HStack(alignment: .top, spacing: Theme.Spacing.md) {
                SVIcon(asset: "V2Alert", size: nightScaled(16)).foregroundStyle(Theme.Colors.error)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(AppCopy.pluginsScanFailedTitle).font(Typography.control(.medium))
                    ForEach(model.scanFailures, id: \.directoryName) { failure in
                        (Text(failure.directoryName).font(Typography.mono(.medium))
                         + Text("  " + failure.reason).font(Typography.mono()).foregroundColor(Theme.Colors.textMuted))
                            .textSelection(.enabled).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(Theme.Spacing.lg)
            .background(Theme.Colors.error.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .padding(.bottom, Theme.Spacing.md)
        }
    }

    /// What the device screen currently shows and who is using the microphone: two read-only fact rows, and write unknown when unreadable.
    private var deviceFactsLine: some View {
        PluginDeviceFactsLine(device: appServices.displayCoordinator, store: store,
                              micText: micListenersText)
    }

    /// Names of plugins subscribed to the microphone and the source each selected; plugin names are the author's copy and are not localized.
    private var micListenersText: String {
        guard !model.micListeners.isEmpty else { return CreatorCopy.pluginsMicListenersNone }
        return model.micListeners
            .map { listener in
                let name = model.plugins.first { $0.pluginID == listener.pluginID }?.displayName ?? listener.pluginID
                return "\(name) (\(micOriginText(listener.origin)))"
            }
            .joined(separator: "\u{3001}") // Chinese enumeration comma (shown in the Chinese UI)
    }

    /// Names of the two microphone sources, matching how they are called in Settings "Audio source".
    private func micOriginText(_ origin: DeviceMicOrigin) -> String {
        switch origin {
        case .deviceMic: L10n.AppDevice.deviceAudioSlashVibeUAC
        case .systemMic: L10n.AppDevice.deviceAudioSystemDefault
        }
    }

    private func chooseAndImportPackage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType.zip, UTType.folder]
        panel.message = CreatorCopy.pluginsImportPanelMessage
        panel.prompt = CreatorCopy.pluginsImportPanelPrompt
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.importPackage(from: url) }
    }

    private func openPluginsFolder() {
        let url = DevicePluginPaths.pluginsDirectoryURL()
        // When there is no directory yet on first install, create it first, so Finder has something to open.
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            SlashVibeLog.log("plugins folder create failed: \(error)", category: .devicePlugin, level: .warning)
        }
        NSWorkspace.shared.open(url)
    }

    private func exportPlugin(_ plugin: DevicePluginConfigInput) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType.zip]
        panel.nameFieldStringValue = "\(plugin.displayName)-v\(plugin.version).zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.export(pluginID: plugin.pluginID, to: url) }
    }

    // MARK: - Empty state (not installed, discovery)

    private func emptyState(title: String, body: String) -> some View {
        VStack(spacing: Theme.Spacing.md) {
            Text(title).font(Typography.sectionTitle()).foregroundStyle(Theme.Colors.textPrimary)
            Text(body).font(Typography.body()).foregroundStyle(Theme.Colors.textMuted)
                .multilineTextAlignment(.center).frame(maxWidth: nightScaled(460))
                .fixedSize(horizontal: false, vertical: true)
            SVOverlayButton(title: CreatorCopy.pluginsImport, kind: .accentOutline, icon: "V2Plus", disabled: model.importing) {
                chooseAndImportPackage()
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(AppCopy.pluginsAgentTitle).font(Typography.control(.semibold))
                Text(AppCopy.pluginsAgentBody).font(Typography.control())
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, Theme.Spacing.lg).padding(.vertical, Theme.Spacing.md)
            .frame(maxWidth: nightScaled(552), alignment: .leading)
            .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Colors.cardBorder, lineWidth: 1))
            .padding(.top, Theme.Spacing.md)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, nightScaled(72))
    }

    // MARK: - Installed: process table + details

    /// Order in the table: by display name; when the selected item is absent it falls to the first item.
    private var rows: [DevicePluginConfigInput] {
        model.plugins.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var selected: DevicePluginConfigInput? {
        rows.first { $0.pluginID == selectedID } ?? rows.first
    }

    /// Minimum width of the detail panel: enough for the three tabs Overview / Settings / Output and two columns of metrics.
    private static let detailMinWidth = nightScaled(340)
    /// When the detail panel is narrower than this width, the four metric blocks become two columns by two rows, so the labels are not truncated.
    private static let statTilesOneRowMinWidth = nightScaled(480)

    /// The table takes 57% of the body (design mock proportion); at narrow widths the detail panel's minimum width is protected first and the table then collapses columns, but not narrower than the width with only the plugin name and switch left.
    /// The sum of the two column widths does not exceed the body: when exceeded `HStack` overflows centered, and the table card's left edge pokes into the sidebar.
    private static func tableWidth(contentWidth: CGFloat) -> CGFloat {
        let available = contentWidth - Theme.Layout.pageGutter
        let narrowest = PluginTableColumns.minimumTableWidth(hiding: PluginTableColumns.mostCollapsed)
        return max(narrowest, min(available * 0.57, available - detailMinWidth))
    }

    private var installed: some View {
        GeometryReader { geometry in
            let gutter = Theme.Layout.pageGutter
            let tableWidth = Self.tableWidth(contentWidth: geometry.size.width)
            let hidden = PluginTableColumns.hiddenColumns(tableWidth: tableWidth)
            HStack(alignment: .top, spacing: gutter) {
                ScrollView(.vertical, showsIndicators: false) {
                    processTable(hiddenColumns: hidden).padding(.bottom, Theme.Layout.pageBottom)
                }
                .frame(width: tableWidth)
                if let plugin = selected {
                    let detailWidth = geometry.size.width - gutter - tableWidth
                    detail(plugin, statTilesPerRow: detailWidth < Self.statTilesOneRowMinWidth ? 2 : 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .id(plugin.pluginID)
                }
            }
        }
        .padding(.bottom, Theme.Layout.pageBottom)
    }

    /// A plugin not yet in the snapshot is displayed as disabled (consistent with the phase the coordinator gives unclaimed plugins).
    private func phase(_ id: String) -> DevicePluginProcessPhase { model.phases[id] ?? .disabled }

    /// Switch state: disabled = off, all other phases (including start failure) are on — enabled plugins stay resident.
    private func isEnabled(_ id: String) -> Bool { phase(id) != .disabled }

    private func isActive(_ id: String) -> Bool { phase(id).isRunning }

    private func processTable(hiddenColumns: Set<Int>) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(spacing: nightScaled(0)) {
                PluginTableRow(cells: PluginTableColumns.header, isHeader: true, hiddenColumns: hiddenColumns)
                    .padding(.horizontal, Theme.Spacing.md)
                ForEach(rows, id: \.pluginID) { plugin in
                    tableRow(plugin, now: context.date, hiddenColumns: hiddenColumns)
                        .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.divider).frame(height: 1) }
                }
                PluginTableRow(cells: [
                    .text(AppCopy.pluginsTotal(rows.filter { isActive($0.pluginID) }.count, rows.count)),
                    .text(totalCpuText), .text(totalMemoryText), .empty, .empty,
                ], isHeader: true, hiddenColumns: hiddenColumns)
                .padding(.horizontal, Theme.Spacing.md)
                .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.divider).frame(height: 1) }
            }
            .padding(.vertical, Theme.Spacing.xs).padding(.horizontal, Theme.Spacing.xs)
            .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Colors.cardBorder, lineWidth: 1))
        }
    }

    private func tableRow(_ plugin: DevicePluginConfigInput, now: Date, hiddenColumns: Set<Int>) -> some View {
        let id = plugin.pluginID
        let status = store.status(id)
        let isSelected = selected?.pluginID == id
        let onDevice = store.isOnDevice(id)
        let label = statusLabel(id)
        // The switch is placed outside the row button: when inside, screen readers and accessibility treat the whole row as one element, and a press only selects the row and cannot flip the switch.
        return Button {
            if selectedID != id { selectedID = id; detailTab = .overview }
        } label: {
            PluginTableRow(cells: [
                .plugin(status: status, name: plugin.displayName, state: (label.text, label.tone), onDevice: onDevice),
                .text(cpuText(id)),
                .text(memoryText(id)),
                .text(uptimeText(id, now: now) ?? PluginTableColumns.unmeasured),
                .empty,
            ], isHeader: false, hiddenColumns: hiddenColumns)
            .padding(.horizontal, Theme.Spacing.md)
            .background(isSelected ? Theme.Colors.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.svPress)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay(alignment: .trailing) {
            SVSwitch(isOn: Binding(get: { isEnabled(id) }, set: { on in
                Task {
                    // Off = stop and remember (not launched at the next start either); on = launch and remove this record from the enabled-state file.
                    if on {
                        await model.enable(pluginID: id)
                    } else {
                        await model.disable(pluginID: id)
                    }
                }
            }), label: AppCopy.pluginsTurnOn(plugin.displayName))
            .frame(width: PluginTableColumns.widths[4], alignment: .trailing)
            .padding(.trailing, Theme.Spacing.md)
        }
    }

    private func uptimeText(_ id: String, now: Date) -> String? {
        guard isActive(id), let since = store.runningSince(id) else { return nil }
        return PluginDuration.text(from: since, to: now)
    }

    // MARK: - Resource readings

    private func cpuText(_ id: String) -> String {
        guard let percent = model.resourceUsage[id]?.cpuPercent else { return PluginTableColumns.unmeasured }
        return percent.formatted(.number.precision(.fractionLength(1)).locale(AppLocale.resolutionLocale)) + "%"
    }

    /// Memory is in MB (same-source reading as the process table); a speech recognition plugin has no resident process and stays "—".
    private func memoryText(_ id: String) -> String {
        guard let bytes = model.resourceUsage[id]?.residentBytes else { return PluginTableColumns.unmeasured }
        let mb = Double(bytes) / 1_048_576
        return mb.formatted(.number.precision(.fractionLength(0...1)).locale(AppLocale.resolutionLocale)) + " MB"
    }

    /// Total row: sums only plugins that have readings, and stays "—" when none do.
    private var totalCpuText: String {
        let percents = rows.compactMap { model.resourceUsage[$0.pluginID]?.cpuPercent }
        guard !percents.isEmpty else { return PluginTableColumns.unmeasured }
        return percents.reduce(0, +).formatted(.number.precision(.fractionLength(1)).locale(AppLocale.resolutionLocale)) + "%"
    }

    private var totalMemoryText: String {
        let byteCounts = rows.compactMap { model.resourceUsage[$0.pluginID]?.residentBytes }
        guard !byteCounts.isEmpty else { return PluginTableColumns.unmeasured }
        let mb = Double(byteCounts.reduce(0, +)) / 1_048_576
        return mb.formatted(.number.precision(.fractionLength(0...1)).locale(AppLocale.resolutionLocale)) + " MB"
    }

    private struct StatusLabel { let text: String; let tone: PluginStatusTone }

    private func statusLabel(_ id: String) -> StatusLabel {
        switch phase(id) {
        case .running:
            StatusLabel(text: AppCopy.pluginsStatusRunning, tone: .running)
        case .waitingForConnection, .initializing:
            // The process is alive but not ready (no handshake, or handshaken but not yet sent ready; reconnects also return here): honestly write "Connecting".
            StatusLabel(text: AppCopy.pluginsStatusConnecting, tone: .pending)
        case .launching: StatusLabel(text: AppCopy.pluginsStatusStarting, tone: .pending)
        case .restarting(let delay):
            StatusLabel(text: AppCopy.pluginsStatusRestartingIn(delay.formatted(.number.precision(.fractionLength(0...1))
                .locale(AppLocale.resolutionLocale))), tone: .pending)
        case .launchFailed:
            // A reason is appended after the status (final "something wrong" version); the full fix is at the top of the detail and in the hover hint.
            if let failure = store.status(id)?.failure {
                StatusLabel(text: "\(AppCopy.pluginsStatusCantStart) · \(PluginFailureCopy.reason(failure))", tone: .error)
            } else {
                StatusLabel(text: AppCopy.pluginsStatusCantStart, tone: .error)
            }
        case .onDemand:
            // The engine could not be resolved on the speech recognition plugin's most recent key press: honestly write the reason; once the environment is fixed the next dictation recovers.
            if let issue = store.status(id)?.engineIssue {
                StatusLabel(text: "\(AppCopy.pluginsStatusCantStart) · \(PluginFailureCopy.reason(.engineNotReady(issue)))", tone: .error)
            } else {
                StatusLabel(text: AppCopy.pluginsStatusOnDemand, tone: .running)
            }
        case .disabled: StatusLabel(text: AppCopy.pluginsStatusStopped, tone: .stopped)
        }
    }

    // MARK: - Details

    private func detail(_ plugin: DevicePluginConfigInput, statTilesPerRow: Int) -> some View {
        let status = store.status(plugin.pluginID)
        return VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            detailHeader(plugin, status: status)
            PluginDetailBody {
                // A speech recognition plugin does not go on screen and has no device screen preview.
                if status?.isSpeechRecognition != true {
                    devicePreview(plugin)
                }
            } content: {
                VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    PluginDetailTabs(selection: $detailTab, titles: [
                        (.overview, AppCopy.pluginsTabOverview),
                        (.settings, AppCopy.pluginsTabSettings),
                        (.output, AppCopy.pluginsTabOutput),
                    ])
                    switch detailTab {
                    case .overview: overview(plugin, status: status, statTilesPerRow: statTilesPerRow)
                    case .settings: settingsTab(plugin)
                    case .output: outputTab(plugin)
                    }
                }
            }
            detailFooter(plugin, status: status)
        }
        .padding(Theme.Spacing.xxl)
        .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Colors.cardBorder, lineWidth: 1))
    }

    private func detailHeader(_ plugin: DevicePluginConfigInput, status: DevicePluginStatus?) -> some View {
        HStack(alignment: .center, spacing: Theme.Spacing.md) {
            PluginIconTile(status: status, side: nightScaled(48))
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                PluginNameLine(name: plugin.displayName, font: Typography.text(.chapterTitle, .medium),
                               status: status, showsBadge: false, nameLineLimit: 2)
                let byline = ([plugin.author].compactMap { $0 } + ["v\(plugin.version)"]).joined(separator: " · ")
                Text(byline).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted).lineLimit(1).help(byline)
            }
            Spacer(minLength: 0)
            SVMenuButton(accessibilityLabel: AppCopy.pluginsMore, width: nightScaled(200), edge: .trailing, sections: {
                [SVMenuSection(items: [
                    SVMenuItem(title: AppCopy.pluginsViewFullLog, icon: .asset("V2Records")) { openLog(plugin) },
                    SVMenuItem(title: AppCopy.pluginsExportEllipsis, icon: .asset("V2Download")) { exportPlugin(plugin) },
                ]),
                 SVMenuSection(items: [
                    SVMenuItem(title: AppCopy.pluginsUninstallEllipsis, icon: .asset("V2Trash"), isDestructive: true) {
                        pendingUninstall = (plugin.pluginID, plugin.displayName)
                    },
                 ])]
            }) {
                PluginMoreFace(page: false)
            }
            .fixedSize()
            .help(AppCopy.pluginsMore)
        }
    }

    /// Device screen preview at the top of the detail: the plugin's latest frame, in logical landscape, the same bytes as what is sent to the device.
    /// The frame passed the screen display service's size validation, the logical picture is the same proportion as the outer frame, and fills the frame without distortion.
    /// Live = it is on the current device endpoint's screen (device slot, real or simulated device) or is holding the inspection surface — frames of both kinds of session are flowing.
    private func devicePreview(_ plugin: DevicePluginConfigInput) -> some View {
        let image = previews.image(for: plugin.pluginID)
        let live = store.isOnDevice(plugin.pluginID) || store.logicalHolder == plugin.pluginID
        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            // The same simulated screen frame (`DeviceScreenFrame`) as the session list preview in Settings › Device.
            DeviceScreenFrame {
                if let image {
                    Image(nsImage: image).resizable()
                } else {
                    Text(AppCopy.pluginsPreviewNone)
                        .font(Typography.caption()).foregroundStyle(Color(hex: 0x8E8E8E))
                        .multilineTextAlignment(.center).padding(Theme.Spacing.xxl)
                }
            }
            if image != nil {
                HStack(spacing: Theme.Spacing.xs) {
                    if live { Circle().fill(Theme.Colors.logoAccent).frame(width: nightScaled(6), height: nightScaled(6)) }
                    Text(live ? AppCopy.pluginsPreviewLive : AppCopy.pluginsPreviewLast)
                }
                .font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
            }
        }
    }

    private func overview(_ plugin: DevicePluginConfigInput, status: DevicePluginStatus?, statTilesPerRow: Int) -> some View {
        let id = plugin.pluginID
        let restarts = store.crashRestarts(id)
        return VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            if let description = plugin.pluginDescription, !description.isEmpty {
                Text(description).font(Typography.control(.medium)).foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if status?.isSpeechRecognition == true {
                Text(AppCopy.pluginsSpeechOverview).font(Typography.control()).foregroundStyle(Theme.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = startProblem(id) {
                HStack(alignment: .top, spacing: Theme.Spacing.md) {
                    SVIcon(asset: "V2Alert", size: nightScaled(16)).foregroundStyle(Theme.Colors.error)
                    VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                        Text(problem).font(Typography.control()).foregroundStyle(Theme.Colors.textPrimary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        // The description tells the user to "copy the log and send it to the plugin author": the log dialog has a copy button.
                        SVOverlayButton(title: CreatorCopy.pluginsLog) { openLog(plugin) }
                    }
                }
                .padding(Theme.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.Colors.error.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            }
            // Uptime and crash restarts are facts of a resident process, which a speech recognition plugin does not have.
            if status?.isSpeechRecognition != true {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                PluginStatTiles(tiles: [
                    PluginStatTile(title: AppCopy.pluginsColumnCPU, value: cpuText(id),
                                   help: model.resourceUsage[id]?.cpuPercent == nil ? AppCopy.pluginsMetricNotMeasured : nil),
                    PluginStatTile(title: AppCopy.pluginsColumnMemory, value: memoryText(id),
                                   help: model.resourceUsage[id]?.residentBytes == nil ? AppCopy.pluginsMetricNotMeasured : nil),
                    PluginStatTile(title: AppCopy.pluginsColumnUptime,
                                   value: uptimeText(id, now: context.date) ?? PluginTableColumns.unmeasured),
                    PluginStatTile(title: AppCopy.pluginsStatRestarts,
                                   value: "\(restarts)"),
                ], perRow: statTilesPerRow)
            }
            }
            let chips = deviceChips(id, status: status)
            if !chips.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    Text(AppCopy.pluginsOnYourDevice).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
                    ForEach(chips, id: \.title) { chip in
                        HStack(spacing: Theme.Spacing.sm) {
                            SVIcon(asset: chip.icon, size: nightScaled(13)).foregroundStyle(Theme.Colors.textMuted)
                            Text(chip.title).font(Typography.caption(.medium)).foregroundStyle(Theme.Colors.textPrimary)
                        }
                        .padding(.horizontal, Theme.Spacing.sm).padding(.vertical, Theme.Spacing.xs)
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                            .stroke(Theme.Colors.nightBorder, lineWidth: 1))
                    }
                }
            }
        }
    }

    private struct DeviceChip { let icon: String; let title: String }

    /// Writes only facts the host knows for certain: it is in the device foreground (a component tree was recently received), and it is receiving the microphone.
    private func deviceChips(_ id: String, status: DevicePluginStatus?) -> [DeviceChip] {
        var chips: [DeviceChip] = []
        if store.isOnDevice(id) {
            chips.append(DeviceChip(icon: "V2Monitor", title: AppCopy.pluginsChipInFront))
        }
        if model.micListeners.contains(where: { $0.pluginID == id }) {
            chips.append(DeviceChip(icon: "V2Mic", title: AppCopy.pluginsChipMic))
        }
        return chips
    }

    /// The reason and fix written at the top of the detail when it cannot start (same wording as the error floating window).
    private func startProblem(_ id: String) -> String? {
        let failure: DevicePluginLaunchFailure
        if phase(id) == .launchFailed, let launchFailure = store.status(id)?.failure {
            failure = launchFailure
        } else if phase(id) == .onDemand, let issue = store.status(id)?.engineIssue {
            failure = .engineNotReady(issue)
        } else {
            return nil
        }
        let text = PluginFailureCopy.text(failure)
        return text.title + "\n" + text.body
    }

    private func detailFooter(_ plugin: DevicePluginConfigInput, status: DevicePluginStatus?) -> some View {
        let enabled = isEnabled(plugin.pluginID)
        // The page entry follows the same rule as the sidebar: a disabled plugin does not offer opening its page.
        let hasPage = enabled && status?.pageURL != nil
        let canRestart = enabled && status?.isSpeechRecognition != true
        return Group {
            if hasPage || canRestart {
                HStack(spacing: Theme.Spacing.sm) {
                    if hasPage {
                        SVOverlayButton(title: AppCopy.pluginsOpenPage) { onOpenPage(plugin.pluginID) }
                    }
                    // Every enabled plugin can be restarted: when start failed it is an explicit retry of the persistent failure.
                    // A speech recognition plugin has no resident process, so there is nothing to restart.
                    if canRestart {
                        SVOverlayButton(title: CreatorCopy.pluginsRestart) {
                            Task { await model.restart(pluginID: plugin.pluginID) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, Theme.Spacing.lg)
                .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.divider).frame(height: 1) }
            }
        }
    }

    private func openLog(_ plugin: DevicePluginConfigInput) {
        logModel = PluginLogModel(coordinator: coordinator, pluginID: plugin.pluginID, title: plugin.displayName)
    }

    // MARK: - Output

    private func outputTab(_ plugin: DevicePluginConfigInput) -> some View {
        Group {
            if let outputModel, outputModel.pluginID == plugin.pluginID {
                PluginOutputTail(model: outputModel) { openLog(plugin) }
            } else {
                Color.clear.frame(height: nightScaled(200))
            }
        }
        .task(id: plugin.pluginID) {
            let next = PluginLogModel(coordinator: coordinator, pluginID: plugin.pluginID, title: plugin.displayName)
            outputModel = next
            await next.load()
        }
    }

    // MARK: - Settings

    private func settingsTab(_ plugin: DevicePluginConfigInput) -> some View {
        VStack(spacing: 0) {
            // The speech recognition plugin's context switches are managed by the host and every speech recognition plugin has them, the same copy as in Settings › Voice.
            if store.status(plugin.pluginID)?.isSpeechRecognition == true {
                SpeechPluginContextSwitchRows(pluginID: plugin.pluginID, speechSettings: appServices.speechSettings)
            }
            PluginConfigForm(plugin: plugin) { key, value in
                await model.setConfigValue(pluginID: plugin.pluginID, key: key, value: value)
            }
        }
    }
}

// MARK: - Components

enum PluginStatusTone { case running, pending, error, stopped }

/// Columns of the process table: the plugin name takes the remaining width and the other four columns have fixed width (design mock V2Plugins `.pm-*`).
/// When the table cannot fit all columns, secondary columns are collapsed per `collapseOrder`, and the plugin name column keeps at least `nameMinWidth`.
enum PluginTableColumns {
    static let unmeasured = "—"
    static let widths: [CGFloat?] = [nil, nightScaled(64), nightScaled(84), nightScaled(104), nightScaled(52)]
    /// Minimum width of the plugin name column: enough for the icon, name, and short status phrase.
    static let nameMinWidth = nightScaled(180)
    /// Collapse plans tried in order (column indexes): first collapse CPU and memory (still present in the detail metric blocks), then uptime. Plugin name and switch are always kept.
    static let collapseOrder: [Set<Int>] = [[], [1, 2], [1, 2, 3]]
    /// The plan when collapsed to the minimum: only plugin name and switch remain.
    static var mostCollapsed: Set<Int> { collapseOrder[collapseOrder.count - 1] }
    /// Sum of the left and right padding of a row and the table card (`processTable`'s xs, the row's md).
    static let horizontalChrome = 2 * (Theme.Spacing.xs + Theme.Spacing.md)

    /// Columns to collapse at table width `tableWidth`: take the first plan that fits, and collapse to the minimum when none fit.
    static func hiddenColumns(tableWidth: CGFloat) -> Set<Int> {
        collapseOrder.first { minimumTableWidth(hiding: $0) <= tableWidth } ?? mostCollapsed
    }

    /// Minimum width of the whole table after collapsing `hidden`.
    static func minimumTableWidth(hiding hidden: Set<Int>) -> CGFloat {
        let fixed = widths.indices.filter { !hidden.contains($0) }.compactMap { widths[$0] }
        return nameMinWidth + fixed.reduce(0, +) + Theme.Spacing.sm * CGFloat(fixed.count) + horizontalChrome
    }

    static var header: [PluginTableRow<EmptyView>.Cell] {
        [.muted(AppCopy.pluginsColumnPlugin), .muted(AppCopy.pluginsColumnCPU), .muted(AppCopy.pluginsColumnMemory),
         .muted(AppCopy.pluginsColumnUptime), .muted(AppCopy.pluginsColumnOn)]
    }
}

struct PluginTableRow<Toggle: View>: View {
    enum Cell {
        case plugin(status: DevicePluginStatus?, name: String, state: (text: String, tone: PluginStatusTone), onDevice: Bool)
        case text(String)
        case muted(String)
        case toggle
        case empty
    }

    let cells: [Cell]
    let isHeader: Bool
    /// Columns (indexes) collapsed at narrow widths, from `PluginTableColumns.hiddenColumns`.
    let hiddenColumns: Set<Int>
    var toggle: Toggle

    init(cells: [Cell], isHeader: Bool, hiddenColumns: Set<Int>, @ViewBuilder toggle: () -> Toggle) {
        self.cells = cells
        self.isHeader = isHeader
        self.hiddenColumns = hiddenColumns
        self.toggle = toggle()
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            ForEach(Array(cells.enumerated()).filter { !hiddenColumns.contains($0.offset) }, id: \.offset) { index, cell in
                let width = PluginTableColumns.widths[index]
                content(cell)
                    .frame(width: width, alignment: index == 0 ? .leading : .trailing)
                    .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            }
        }
        .frame(minHeight: nightScaled(isHeader ? 36 : 58))
    }

    @ViewBuilder
    private func content(_ cell: Cell) -> some View {
        switch cell {
        case .plugin(let status, let name, let state, let onDevice):
            HStack(spacing: Theme.Spacing.md) {
                PluginIconTile(status: status, side: nightScaled(32))
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    PluginNameLine(name: name, font: Typography.body(.medium), status: status, showsBadge: true)
                    HStack(spacing: Theme.Spacing.sm) {
                        PluginStatusDot(tone: state.tone)
                        Text(state.text).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
                            .help(state.text)
                        if onDevice {
                            HStack(spacing: Theme.Spacing.xs) {
                                SVIcon(asset: "V2Monitor", size: nightScaled(11))
                                Text(AppCopy.pluginsOnDevice).font(Typography.caption(.medium))
                            }
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .padding(.horizontal, Theme.Spacing.xs).padding(.vertical, nightScaled(1))
                            .background(Theme.Colors.logoAccent.opacity(0.16),
                                        in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                        }
                    }
                }
            }
        case .text(let text):
            Text(text).font(isHeader ? Typography.caption() : Typography.control(.medium)).monospacedDigit()
                .foregroundStyle(isHeader ? Theme.Colors.textMuted : Theme.Colors.textPrimary).lineLimit(1)
        case .muted(let text):
            Text(text).font(isHeader ? Typography.caption() : Typography.control()).monospacedDigit()
                .foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
                .help(text == PluginTableColumns.unmeasured ? AppCopy.pluginsMetricNotMeasured : "")
        case .toggle:
            toggle
        case .empty:
            Color.clear.frame(height: 1)
        }
    }
}

extension PluginTableRow where Toggle == EmptyView {
    init(cells: [Cell], isHeader: Bool, hiddenColumns: Set<Int>) {
        self.init(cells: cells, isHeader: isHeader, hiddenColumns: hiddenColumns) { EmptyView() }
    }
}

/// The plugin name line: name, type tag, plugin badge. When it does not fit, the badge is collapsed first, then the type tag, and the name always stays;
/// when only the name still does not fit it wraps per `nameLineLimit`, and is truncated beyond that.
struct PluginNameLine: View {
    let name: String
    let font: Font
    let status: DevicePluginStatus?
    let showsBadge: Bool
    var nameLineLimit = 1

    var body: some View {
        let kind = status?.isSpeechRecognition == true ? AppCopy.pluginsKindSpeech : nil
        let badge = showsBadge ? status?.badge.flatMap { $0.isEmpty ? nil : $0 } : nil
        ViewThatFits(in: .horizontal) {
            line(kind: kind, badge: badge)
            line(kind: kind, badge: nil)
            Text(name).font(font).foregroundStyle(Theme.Colors.textPrimary).lineLimit(nameLineLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
        // One hover hint for the whole row: when the name is truncated or a tag is collapsed the full name is visible, and when there is a badge its explanation is appended.
        .help(badge.map { "\(name) · \(AppCopy.pluginsBadge($0))" } ?? name)
    }

    private func line(kind: String?, badge: String?) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text(name).font(font).foregroundStyle(Theme.Colors.textPrimary).lineLimit(1)
            if let kind {
                PluginKindTag(title: kind)
            }
            // The sidebar badge set by the plugin itself, displayed as is.
            if let badge {
                Text(badge).font(Typography.caption(.semibold)).monospacedDigit()
                    .foregroundStyle(Theme.Colors.accentGreen).lineLimit(1)
            }
        }
    }
}

/// Plugin type tag (e.g. "Speech recognition"): a small outlined capsule beside the name.
struct PluginKindTag: View {
    let title: String

    var body: some View {
        Text(title).font(Typography.caption(.medium)).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
            .padding(.horizontal, Theme.Spacing.xs).padding(.vertical, nightScaled(1))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                .stroke(Theme.Colors.nightBorder, lineWidth: 1))
            .fixedSize()
    }
}

struct PluginStatusDot: View {
    let tone: PluginStatusTone
    var body: some View {
        Circle().fill(color).frame(width: nightScaled(6), height: nightScaled(6))
    }

    private var color: Color {
        switch tone {
        case .running: Theme.Colors.logoAccent
        case .pending: Theme.Colors.warning
        case .error: Theme.Colors.error
        case .stopped: Theme.Colors.textMuted
        }
    }
}

/// Plugin icon tile: the icon comes from `page.icon` in the package, and a generic icon is used if it cannot be read.
struct PluginIconTile: View {
    let status: DevicePluginStatus?
    let side: CGFloat

    var body: some View {
        Group {
            if let status {
                PluginIcon(status: status, size: side * 0.5)
            } else {
                SVIcon(asset: "V2Grid", size: side * 0.5)
            }
        }
        .foregroundStyle(Theme.Colors.inkSecondaryStrong)
        .frame(width: side, height: side)
        .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}

/// "Overview / Settings / Output" in the detail.
private struct PluginDetailTabs<Value: Hashable>: View {
    @Binding var selection: Value
    let titles: [(Value, String)]

    var body: some View {
        HStack(spacing: nightScaled(0)) {
            ForEach(titles, id: \.0) { value, title in
                Button { selection = value } label: {
                    Text(title).font(Typography.control(.medium))
                        .foregroundStyle(selection == value ? Theme.Colors.textPrimary : Theme.Colors.textMuted)
                        .padding(.horizontal, Theme.Spacing.md).frame(height: nightScaled(30))
                        .background(selection == value ? Theme.Colors.mainBackground : .clear,
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.svPress)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(nightScaled(3))
        .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}

/// Metric blocks in the detail overview, `perRow` blocks per row.
private struct PluginStatTiles: View {
    let tiles: [PluginStatTile]
    let perRow: Int

    var body: some View {
        VStack(spacing: Theme.Spacing.sm) {
            ForEach(Array(stride(from: 0, to: tiles.count, by: perRow)), id: \.self) { start in
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(start..<min(start + perRow, tiles.count), id: \.self) { tiles[$0] }
                }
            }
        }
    }
}

private struct PluginStatTile: View {
    let title: String
    let value: String
    var help: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
            Text(value).font(Typography.text(.sectionTitle, .medium)).monospacedDigit()
                .foregroundStyle(Theme.Colors.textPrimary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(Theme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.nightControl.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .help(help ?? "")
    }
}

/// Appearance of the "More" button in the page header and the top right of the detail.
private struct PluginMoreFace: View {
    let page: Bool
    var body: some View {
        Image(systemName: "ellipsis").font(Typography.symbol(.control, .semibold))
            .foregroundStyle(Theme.Colors.textPrimary)
            .frame(width: nightScaled(page ? 36 : 32), height: nightScaled(page ? 36 : 32))
            .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).stroke(Theme.Colors.nightBorder, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

/// The "Output" tab: the most recent output lines, with the full content in the log dialog.
private struct PluginOutputTail: View {
    @ObservedObject var model: PluginLogModel
    let onOpenFull: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Group {
                if model.lines.isEmpty {
                    Text(CreatorCopy.pluginsLogEmpty).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
                        .frame(maxWidth: .infinity, minHeight: nightScaled(160))
                } else {
                    VStack(alignment: .leading, spacing: nightScaled(2)) {
                        ForEach(Array(model.lines.suffix(40).enumerated()), id: \.offset) { _, line in
                            Text(line.text).lineLimit(2).textSelection(.enabled)
                                .foregroundStyle(line.isError ? Theme.Colors.error : Theme.Colors.textSecondary)
                        }
                    }
                    .font(Typography.mono())
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(Theme.Spacing.md)
            .background(Theme.Colors.mainBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            SVSmallButton(title: AppCopy.pluginsViewFullLog, action: onOpenFull)
        }
    }
}

/// Uptime: written per the UI language (e.g. "2 hr, 14 min"), at most two units.
enum PluginDuration {
    static func text(from start: Date, to end: Date) -> String {
        let seconds = max(0, end.timeIntervalSince(start))
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = AppLocale.resolutionLocale
        formatter.calendar = calendar
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = seconds < 60 ? [.second] : [.day, .hour, .minute]
        return formatter.string(from: seconds) ?? PluginTableColumns.unmeasured
    }
}

/// A read-only fact row below the page header: what the device screen shows (built-in / plugin / name picture) and who is using the microphone.
private struct PluginDeviceFactsLine: View {
    @ObservedObject var device: DisplayCoordinator
    @ObservedObject var store: DevicePluginStore
    let micText: String

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Text(AppCopy.pluginsDeviceScreenLine(screenText))
            Text("·")
            Text(AppCopy.pluginsMicLine(micText))
        }
        .font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
    }

    private var screenText: String {
        guard device.connectionState.phase == .ready else { return AppCopy.pluginsDeviceNotConnected }
        switch store.shownSource {
        case .builtin?:
            return CreatorCopy.pluginsDisplaySourceMonitor
        case .plugin(let id)?:
            return pluginName(id)
        case .nameCard(let id)?:
            return "\(pluginName(id)) · \(CreatorCopy.pluginsDisplayNameCard)"
        case nil:
            return CreatorCopy.pluginsDisplaySourceUnknown
        }
    }

    private func pluginName(_ pluginID: String) -> String {
        store.status(pluginID)?.manifest.displayName ?? pluginID
    }
}
