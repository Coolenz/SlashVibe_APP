import AppKit
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

enum SettingsChapter: String, CaseIterable, Identifiable {
    case account, voice, software, device, buttons, general, about, developer
    var id: String { rawValue }
    /// When Settings is opened from the menu or the avatar menu it lands on "General".
    static let landing: SettingsChapter = .general
    var title: String {
        switch self {
        case .account: CreatorCopy.account
        case .voice: CreatorCopy.voice
        case .software: AppCopy.agentsChapter
        case .device: CreatorCopy.device
        case .buttons: AppCopy.buttons
        case .general: CreatorCopy.general
        case .about: CreatorCopy.about
        case .developer: AppCopy.developer
        }
    }
    var icon: String {
        switch self {
        case .account: "V2User"
        case .voice: "V2Mic"
        case .software: "V2Bot"
        case .device: "V2Monitor"
        case .buttons: "V2Gamepad"
        case .general: "V2Sliders"
        case .about: "V2Info"
        case .developer: "V2Chip"
        }
    }
}

struct SettingsContinuousView: View {
    @ObserveDebugUIHotReload private var uiHotReload

    @Environment(\.locale) private var interfaceLocale
    @EnvironmentObject private var appServices: AppServices
    @AppStorage(AppPreferenceKeys.Developer.mode) private var developerMode = false
    @ObservedObject private var deviceWindow = DeviceWindowPresence.shared
    @AppStorage(AppPreferenceKeys.AgentIsland.enabled) private var islandDebugEnabled = false
    let initialChapter: SettingsChapter
    let onBack: () -> Void
    @State private var selected = SettingsChapter.landing
    @State private var navigating = false
    @State private var showFirmware = false
    @State private var showSoftwareUpdate = false
    @State private var rerunPresented = false
    @State private var repairPresented = false
    @State private var connectionHelpPresented = false
    @State private var pendingKeymapImport: KeymapImportReview?
    @State private var keymapScriptEdit: KeymapScriptEdit?
    @AppStorage(AppPreferenceKeys.Records.retentionDays) private var recordsRetentionDays = 0
    @State private var loginItemStatus: LoginItemController.Status?
    @State private var loginItemFailed = false
    @AppStorage(AppPreferenceKeys.AgentSessions.ordering) private var sessionOrdering = AgentSessionOrdering.default.rawValue
    @AppStorage(AppLocale.preferenceKey) private var language = ""
    @StateObject private var permissions = OnboardingPermissionMonitor()

    /// When a full-page overlay is open, freeze the scroll linkage and hit testing underneath.
    private var isShowingPageOverlay: Bool {
        showFirmware || showSoftwareUpdate
    }

    var body: some View {
        Group {
            let _ = interfaceLocale
            ScrollViewReader { proxy in
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        // Back sits to the left of the "Settings" title and reads together with the title as "‹ Settings"; the top edge yields to the window traffic lights.
                        HStack(spacing: Theme.Spacing.xs) {
                            SVIconButton(asset: "V2ChevronLeft", size: 18, frame: 28, label: CreatorCopy.back, action: onBack)
                                .padding(.leading, -Theme.Spacing.xs)
                            Text(CreatorCopy.settings)
                                .font(Typography.chapterTitle())
                                .foregroundStyle(Theme.Colors.textPrimary)
                        }
                        .padding(.top, 32).padding(.bottom, Theme.Spacing.xxl)
                        // One column all the way, no grouping: Account at the top; plugin management and each plugin's own settings at the bottom.
                        VStack(spacing: Theme.Spacing.md) {
                            navItem(.account, proxy: proxy)
                            navItem(.general, proxy: proxy)
                            navItem(.voice, proxy: proxy)
                            navItem(.buttons, proxy: proxy)
                            navItem(.device, proxy: proxy)
                            navItem(.software, proxy: proxy)
                            navItem(.about, proxy: proxy)
                            navItem(.developer, proxy: proxy)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, Theme.Spacing.xxl).padding(.trailing, Theme.Layout.night(42))
                    .padding(.top, Theme.Spacing.lg).padding(.bottom, Theme.Layout.night(37))
                    .frame(width: Theme.Layout.sidebarWidth)
                    .background(Theme.Colors.shellBackground)

                    // Design mock: the Settings page shows only the current chapter at a time, and the left navigation switches chapters.
                    ScrollView(.vertical, showsIndicators: false) {
                        PageContainer(maxWidth: Theme.Layout.settingsContentMaxWidth, top: Theme.Layout.pageTop + Theme.Layout.pageTitleOffset,
                                      bottom: nightScaled(100)) {
                        VStack(alignment: .leading, spacing: 48) {
                            switch selected {
                            case .account: chapter(.account, hint: AppCopy.accountSubtitle) { SettingsAccountChapter() }
                            case .voice: chapter(.voice, hint: CreatorCopy.voiceHint) { voiceContent }
                            case .software: chapter(.software, hint: AppCopy.agentsChapterHint) { softwareContent }
                            case .device: chapter(.device, hint: AppCopy.deviceChapterHint) {
                                SettingsDeviceOverview(device: appServices.displayCoordinator,
                                    updateBadge: appServices.updateBadgeStore,
                                    power: appServices.txPowerCoordinator,
                                    isFirmwarePresented: showFirmware,
                                    onFirmware: { showFirmware = true },
                                    onRepair: { repairPresented = true },
                                    onConnectionHelp: { connectionHelpPresented = true })
                                ScreenBrightnessSection(screenSettingsCoordinator: appServices.screenSettingsCoordinator)
                                SpeakerVolumeSection(screenSettingsCoordinator: appServices.screenSettingsCoordinator,
                                    device: appServices.displayCoordinator)
                                // Ordering of the Agent session list on the device (it belongs to the device section).
                                sessionOrderingSection
                                // Ordinary users need only these in this chapter: whether it is connected, the firmware version, whether there is an update (the overview above).
                                // The Mac microphone device, screen and sound, indicator light, initialization, calibration, and so on are meaningless to ordinary users,
                                // and the whole block is shown only when developer mode is on. Which microphone a dictation uses is set under Voice, for everyone.
                                if developerMode {
                                SettingsDeviceSection(
                                    audioInputSettings: appServices.audioInputSettings,
                                    audioInputRoutingDiagnostics: appServices.audioInputRoutingDiagnostics,
                                    screenSettingsCoordinator: appServices.screenSettingsCoordinator,
                                    wirelessHallCoordinator: appServices.wirelessHallCoordinator,
                                    initializationCoordinator: appServices.deviceInitializationCoordinator,
                                    txPowerCoordinator: appServices.txPowerCoordinator,
                                    screenBoardLEDCoordinator: appServices.screenBoardLEDCoordinator)
                                }
                            }
                            case .buttons: chapter(.buttons, hint: AppCopy.buttonsSubtitle) {
                                SettingsButtonsChapter(keymap: appServices.keymap,
                                    reviewImport: { pendingKeymapImport = $0 },
                                    editScript: { keymapScriptEdit = $0 })
                            }
                            case .general: chapter(.general, hint: CreatorCopy.generalHint) { generalContent }
                            case .about: chapter(.about, hint: AppCopy.aboutSubtitle) { aboutContent }
                            case .developer: chapter(.developer, hint: AppCopy.developerSubtitle) { developerContent }
                            }
                        }
                        }
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(key: SettingsScrollLayoutPreference.self,
                                    value: SettingsScrollLayout(contentFrame: geometry.frame(in: .named("settingsScroll"))))
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    // This chapter's content is rebuilt by UI language: most subviews take copy directly and do not refresh themselves with the locale environment.
                    .id(interfaceLocale.identifier)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: SettingsScrollLayoutPreference.self,
                                value: SettingsScrollLayout(viewportFrame: geometry.frame(in: .named("settingsScroll"))))
                        }
                    }
                    .coordinateSpace(name: "settingsScroll")

                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.Colors.mainBackground)
                }
                .foregroundStyle(Theme.Colors.textPrimary)
                .task {
                    permissions.startPolling()
                    selected = initialChapter
                    navigating = true
                    if initialChapter != .account { proxy.scrollTo(initialChapter.id, anchor: .top) }
                    await Task.yield()
                    navigating = false
                }
                .onDisappear { permissions.stopPolling() }
                .allowsHitTesting(!isShowingPageOverlay)
                .overlay {
                if showFirmware {
                    FirmwarePageView(coordinator: appServices.deviceFirmwareWorkflowCoordinator,
                        remoteFlow: appServices.deviceFirmwareRemoteUpdateFlow,
                        device: appServices.displayCoordinator,
                        isServiceActive: { appServices.credentials.isLoggedIn },
                        onBack: { showFirmware = false },
                        onUpdateApp: {
                            showFirmware = false
                            selected = .about
                            withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(SettingsChapter.about.id, anchor: .top) }
                        })
                }
                if showSoftwareUpdate {
                    SoftwareUpdatePageView(coordinator: appServices.softwareUpdateCoordinator,
                        relaunch: { appServices.requestRelaunch?() },
                        onBack: { showSoftwareUpdate = false })
                }
                if let edit = keymapScriptEdit {
                    KeymapScriptEditorDialog(edit: edit, onCancel: { keymapScriptEdit = nil }) { script in
                        appServices.keymap.set(.steps([.script(script)]), for: edit.trigger, app: edit.app)
                        keymapScriptEdit = nil
                    }
                }
                if let review = pendingKeymapImport {
                    KeymapImportReviewDialog(review: review, onCancel: { pendingKeymapImport = nil }) {
                        pendingKeymapImport = nil
                        if let problem = appServices.keymap.importFile(review.data) {
                            SlashVibeLog.log("keymap import after review failed: \(problem)", category: .display, level: .warning)
                        }
                    }
                }
                if connectionHelpPresented {
                    DeviceConnectionHelpDialog { connectionHelpPresented = false }
                }
                if repairPresented {
                    DeviceRepairDialog(coordinator: appServices.deviceInitializationCoordinator) { repairPresented = false }
                }
                if rerunPresented {
                    SVConfirmDialog(title: CreatorCopy.rerun, message: CreatorCopy.rerunConfirm, confirm: CreatorCopy.rerun,
                        onCancel: { rerunPresented = false }, onConfirm: {
                            rerunPresented = false
                            Task { await Task.yield(); appServices.onboarding.resetForRerun() }
                        })
                }
                }
            }
        }.debugUIHotReloadable()
    }

    private func chapter<Content: View>(_ chapter: SettingsChapter, hint: String, title: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SVSettingsChapterHeader(title: title ?? chapter.title, subtitle: hint)
            content()
        }
        .id(chapter.id)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: SettingsScrollLayoutPreference.self,
                    value: SettingsScrollLayout(chapterTops: [chapter: geometry.frame(in: .named("settingsScroll")).minY]))
            }
        }
    }

    private func navItem(_ chapter: SettingsChapter, proxy: ScrollViewProxy) -> some View {
        SVSidebarItem(title: chapter.title, icon: chapter.icon, isSelected: selected == chapter) {
            jump(to: chapter, proxy: proxy)
        }
    }

    private func jump(to chapter: SettingsChapter, proxy: ScrollViewProxy) {
        navigating = true
        selected = chapter
        proxy.scrollTo(chapter.id, anchor: .top)
        Task { try? await Task.sleep(for: .milliseconds(400)); navigating = false }
    }

    private var voiceContent: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            VoicePageView(
                usageStatsStore: appServices.usageStatsStore,
                capabilitiesProvider: appServices.capabilitiesProvider,
                speechSettings: appServices.speechSettings,
                devicePlugins: appServices.devicePlugins,
                pluginStore: appServices.devicePluginStore
            )
            // Final v133: permissions list only those not yet granted, with the description saying what each governs and which others are already granted; when all are granted the whole group is hidden.
            let missing = missingPermissions
            if !missing.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    SVSettingsGroupLabel(CreatorCopy.permissions)
                    SVSettingsCard {
                        Group {
                            ForEach(Array(missing.enumerated()), id: \.element.title) { index, item in
                                SVSettingsRow(title: item.title, hint: permissionHint(item), hintBelow: true,
                                              showsDivider: index < missing.count - 1) {
                                    SVSmallButton(title: item.actionTitle, action: item.action)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    private var softwareContent: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            // How to use the device keys is explained only in the "Buttons" chapter; only the connection switches go here.
            // OpenCode is not listed: the device dashboard does not show its sessions (design/agents/opencode.md "Presentation"), and turning it on shows nothing.
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.agentsGroup)
                SVSettingsCard {
                    Group {
                        monitorToggleRow(title: "Claude Code", provider: .claudeCode)
                        monitorToggleRow(title: "Codex", provider: .codex)
                        codexTrustNotice
                        grokBotToggleRow
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var sessionOrderingSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SVSettingsGroupLabel(AppCopy.deviceSessionsGroup)
            SVSettingsCard {
                Group {
                    DeviceSessionOrderingPicker(ordering: Binding(
                        get: { AgentSessionOrdering(rawValue: sessionOrdering) ?? .default },
                        set: { sessionOrdering = $0.rawValue }))
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Monitoring switch row: on = install hooks (take over events such as approval/questions), off = uninstall.
    /// The spinner in progress and the failure reason sit to the left of the switch, and appearing or disappearing does not change the row height.
    private func monitorToggleRow(title: String, provider: HookIntegrationStore.Provider,
                                  last: Bool = false) -> some View {
        let store = appServices.hookIntegration
        return SVSettingsRow(title: title, showsDivider: !last) {
            if store.isInFlight(provider) {
                ProgressView().controlSize(.small)
            } else if store.isEnabled(provider), store.lastFailureText(for: provider) == nil {
                AgentSessionStatusWord(display: appServices.displayCoordinator,
                                       providers: provider == .claudeCode ? [.claudeCode] : [.codexApp, .codexCLI])
            }
            if store.isInFlight(provider) {
                ProgressView().controlSize(.small)
            } else if let failure = store.lastFailureText(for: provider), !store.isEnabled(provider) {
                // One line truncated with hover to see the full text: two lines would stretch this row.
                Text(failure).font(Typography.caption()).foregroundStyle(Theme.Colors.error)
                    .lineLimit(1).truncationMode(.tail).help(failure)
            }
            SVSwitch(isOn: Binding(get: { store.isEnabled(provider) }, set: { store.setEnabled($0, for: provider) }),
                     label: title)
        }
    }

    /// Grok Bot: reads only the local conversation cache, installs no hook, and the switch takes effect immediately.
    private var grokBotToggleRow: some View {
        let store = appServices.hookIntegration
        return SVSettingsRow(title: "Grok Bot", hint: AppCopy.grokBotHint, hintBelow: true, showsDivider: false) {
            if store.grokBotEnabled {
                // Grok Bot on the dashboard reuses geminiCLI's provider encoding (`AgentMonitorDisplayProjection`).
                AgentSessionStatusWord(display: appServices.displayCoordinator, providers: [.geminiCLI])
            }
            SVSwitch(isOn: Binding(get: { store.grokBotEnabled }, set: { store.setGrokBotEnabled($0) }),
                     label: "Grok Bot")
        }
    }

    /// Codex trust pending: amber row + retry (copy shared with the onboarding page).
    @ViewBuilder
    private var codexTrustNotice: some View {
        let store = appServices.hookIntegration
        if store.codexTrustPendingReason != nil {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.waitOrange)
                Text(L10n.AppOnboarding.onboardingAgentCodexTrustPending)
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.waitOrange)
                Spacer(minLength: 8)
                SVSmallButton(title: L10n.AppOnboarding.onboardingAgentCodexTrustRetry) {
                    store.retryCodexTrust()
                }
            }
            .padding(.vertical, Theme.Spacing.md)
        }
    }

    private var generalContent: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.interfaceGroup)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: CreatorCopy.language, hint: CreatorCopy.languageHint, hintBelow: true, showsDivider: false) {
                            SVSelect(values: [("en", "English"), ("zh-Hans", "\u{7B80}\u{4F53}\u{4E2D}\u{6587}")], selection: Binding(get: {
                                language.isEmpty ? AppLocale.resolvedIdentifier : language
                            }, set: { language = $0 }))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.startupGroup)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: AppCopy.launchAtLogin, hint: launchAtLoginHint, hintBelow: true, showsDivider: false) {
                            if loginItemStatus == .requiresApproval || loginItemFailed {
                                SVLink(title: CreatorCopy.openSystemSettings) { appServices.loginItem.openSystemSettings() }
                            }
                            SVSwitch(isOn: Binding(get: { loginItemStatus != nil && loginItemStatus != .disabled },
                                                   set: { setLaunchAtLogin($0) }),
                                     label: AppCopy.launchAtLogin)
                            .disabled(loginItemStatus == nil)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .onAppear { loginItemStatus = appServices.loginItem.status }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                loginItemStatus = appServices.loginItem.status
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.privacyGroup)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: AppCopy.recordsRetention, hint: AppCopy.recordsRetentionHint, hintBelow: true, showsDivider: false) {
                            SVSelect(values: [("0", AppCopy.retentionForever)] + [90, 30, 7].map { ("\($0)", AppCopy.retentionDays($0)) },
                                     selection: Binding(get: { "\(recordsRetentionDays)" }, set: { value in
                                         recordsRetentionDays = Int(value) ?? 0
                                         Task { await appServices.recordsPageModel.applyRetention(days: recordsRetentionDays) }
                                     }))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.helpGroup)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: AppCopy.onboardingGuide, hint: CreatorCopy.rerunHint, hintBelow: true, showsDivider: false) {
                            SVSmallButton(title: CreatorCopy.rerun) { rerunPresented = true }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }

        }
    }

    private var launchAtLoginHint: String? {
        if loginItemFailed { return AppCopy.launchAtLoginFailed }
        return loginItemStatus == .requiresApproval ? AppCopy.launchAtLoginApproval : nil
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try appServices.loginItem.setEnabled(enabled)
            loginItemFailed = false
        } catch {
            loginItemFailed = true
            SlashVibeLog.log("launch at login change failed: \(error.localizedDescription)", category: .ui, level: .warning)
        }
        loginItemStatus = appServices.loginItem.status
    }

    /// Developer (a separate chapter): developer mode, simulated device (no need to connect a device),
    /// Agent Island (debug).
    /// When developer mode is on, the Node path used by plugins and per-app key rules appear additionally (ordinary users use only the mapping in the "Buttons" chapter).
    private var developerContent: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.developer)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: AppCopy.developerMode, hint: AppCopy.developerModeHint, hintBelow: true,
                                      showsDivider: true) {
                            SVSwitch(isOn: $developerMode, label: AppCopy.developerMode)
                        }
                        SVSettingsRow(title: AppCopy.deviceWindowDebug, hint: AppCopy.deviceWindowDebugHint, hintBelow: true,
                                      showsDivider: true) {
                            SVSwitch(isOn: Binding(get: { deviceWindow.isEnabled },
                                                   set: { DeviceWindowPanel.shared.setEnabled($0) }),
                                     label: AppCopy.deviceWindowDebug)
                        }
                        SVSettingsRow(title: AppCopy.agentIslandDebug, hint: AppCopy.agentIslandDebugHint, hintBelow: true,
                                      showsDivider: false) {
                            SVSwitch(isOn: $islandDebugEnabled, label: AppCopy.agentIslandDebug)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.devButtonsGroup)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: AppCopy.devPerAppRules, hint: AppCopy.devPerAppRulesHint, hintBelow: true,
                                      showsDivider: false) {
                            SVSmallButton(title: AppCopy.devOpenInButtons) { selected = .buttons }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var aboutContent: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel("SlashVibe")
                SVSettingsCard {
                    Group {
                        row(AppCopy.aboutVersion, value: versionText)
                        if appServices.credentials.canCheckForUpdates {
                            AboutSoftwareUpdateRow(badge: appServices.updateBadgeStore,
                                onCheck: { Task {
                                    let snapshot = await appServices.softwareUpdateCoordinator.check(manual: true)
                                    if snapshot.available != nil { showSoftwareUpdate = true }
                                } },
                                onViewUpdate: { showSoftwareUpdate = true })
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.helpGroup)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: AppCopy.onboardingGuide) {
                            SVSmallButton(title: AppCopy.openLink) { rerunPresented = true }
                        }
                        SVSettingsRow(title: AppCopy.aboutCommunity) {
                            SVSmallButton(title: CreatorCopy.joinDiscord) { NSWorkspace.shared.open(SupportLinks.discord) }
                        }
                        SVSettingsRow(title: CreatorCopy.contactUs, showsDivider: false) {
                            SVSmallButton(title: AppCopy.aboutEmailSupport) { NSWorkspace.shared.open(SupportLinks.gmailCompose) }
                                .help(SupportLinks.email)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.legalGroup)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: AppCopy.privacyPolicy, showsDivider: false) {
                            SVSmallButton(title: AppCopy.openLink) { NSWorkspace.shared.open(SupportLinks.privacy) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// "1.9.0 (412)": when the version cannot be read, write "Not available".
    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        guard let version else { return CreatorCopy.notRetrieved }
        return build.map { "\(version) (\($0))" } ?? version
    }

    private func row(_ title: String, value: String) -> some View {
        SVSettingsRow(title: title) { SVSettingsValue(value) }
    }

    private struct PermissionItem {
        let title: String
        let need: String
        let granted: Bool
        let actionTitle: String
        var extraHint: String? = nil
        let action: () -> Void
    }

    private var allPermissions: [PermissionItem] {
        [PermissionItem(title: OnboardingCopy.microphone, need: AppCopy.permissionNeedMic,
                        granted: permissions.microphone == .granted,
                        actionTitle: permissions.microphone == .denied ? CreatorCopy.openSystemSettings : OnboardingCopy.enable,
                        action: permissions.requestMicrophone),
         PermissionItem(title: OnboardingCopy.accessibility, need: AppCopy.permissionNeedAccessibility,
                        granted: permissions.accessibilityGranted, actionTitle: CreatorCopy.openSystemSettings,
                        action: permissions.openAccessibilitySettings),
         PermissionItem(title: OnboardingCopy.screen, need: AppCopy.permissionNeedScreen,
                        granted: permissions.screenRecordingGranted, actionTitle: CreatorCopy.openSystemSettings,
                        extraHint: CreatorCopy.restartHint, action: permissions.openScreenRecordingSettings)]
    }

    private var missingPermissions: [PermissionItem] { allPermissions.filter { !$0.granted } }

    private func permissionHint(_ item: PermissionItem) -> String {
        var parts = [AppCopy.voicePermissionMissing(item.need)]
        let allowed = allPermissions.filter(\.granted).map(\.title)
        if !allowed.isEmpty {
            let names = allowed.count == 1 ? allowed[0]
                : AppCopy.listJoinAnd(allowed.dropLast().joined(separator: ", "), allowed[allowed.count - 1])
            parts.append(allowed.count == 1 ? AppCopy.voicePermissionOtherAllowed(names)
                                            : AppCopy.voicePermissionOthersAllowed(names))
        }
        let separator = AppCopy.sentenceSeparator
        // Every sentence ends with a period; the system-provided restart note itself carries a period and is appended directly.
        let sentences = parts.joined(separator: separator) + separator.trimmingCharacters(in: .whitespaces)
        guard let extra = item.extraHint else { return sentences }
        return sentences + (separator.hasSuffix(" ") ? " " : "") + extra
    }
}

/// Software update summary row in the About section: in the latest state it triggers a check directly here; with an update or failure details, it expands into the update dialog.
private struct AboutSoftwareUpdateRow: View {
    @ObservedObject var badge: UpdateBadgeStore
    let onCheck: () -> Void
    let onViewUpdate: () -> Void

    var body: some View {
        SVSettingsRow(title: AppCopy.aboutUpdates, hint: statusText, hintBelow: true, showsDivider: false) { actions }
    }

    private var hasUpdate: Bool {
        switch badge.softwareSummary.phase {
        case .available, .downloading, .readyToInstall, .installing, .installed: true
        default: false
        }
    }

    private var statusText: String {
        let summary = badge.softwareSummary
        if summary.phase == .checking { return CreatorCopy.softwareCheckingTitle }
        if hasUpdate {
            return summary.availableVersionText.isEmpty
                ? CreatorCopy.softwareAvailableTitle
                : CreatorCopy.softwareUpdateToVersion(summary.availableVersionText)
        }
        if summary.failureIsRetryable != nil { return CreatorCopy.softwareUpdateFailed }
        return CreatorCopy.softwareUpToDateTitle
    }

    @ViewBuilder private var actions: some View {
        if badge.softwareSummary.phase == .checking {
            EmptyView()
        } else if hasUpdate {
            SVSmallButton(title: CreatorCopy.softwareViewUpdate, kind: .accent, action: onViewUpdate)
        } else if badge.softwareSummary.failureIsRetryable == false {
            SVSmallButton(title: CreatorCopy.softwareViewUpdate, action: onViewUpdate)
        } else {
            SVSmallButton(title: CreatorCopy.softwareCheck, action: onCheck)
        }
    }
}

struct SettingsScrollLayout: Equatable {
    var chapterTops: [SettingsChapter: CGFloat] = [:]
    var contentFrame: CGRect?
    var viewportFrame: CGRect?

    var activeChapter: SettingsChapter? {
        if let contentFrame, let viewportFrame,
           viewportFrame.height > 0,
           contentFrame.height > viewportFrame.height + 1,
           contentFrame.minY < viewportFrame.minY,
           contentFrame.maxY <= viewportFrame.maxY + 1,
           chapterTops[.about] != nil {
            return .about
        }
        return SettingsChapter.allCases.last { (chapterTops[$0] ?? .infinity) <= 60 }
    }
}

private struct SettingsScrollLayoutPreference: PreferenceKey {
    static let defaultValue = SettingsScrollLayout()
    static func reduce(value: inout SettingsScrollLayout, nextValue: () -> SettingsScrollLayout) {
        let next = nextValue()
        value.chapterTops.merge(next.chapterTops, uniquingKeysWith: { $1 })
        if let frame = next.contentFrame { value.contentFrame = frame }
        if let frame = next.viewportFrame { value.viewportFrame = frame }
    }
}

private struct SettingsDeviceOverview: View {

    @Environment(\.locale) private var interfaceLocale
    @ObservedObject var device: DisplayCoordinator
    @ObservedObject var updateBadge: UpdateBadgeStore
    @AppStorage(AppPreferenceKeys.Developer.mode) private var developerMode = false
    let power: TXPowerCoordinator
    let isFirmwarePresented: Bool
    let onFirmware: () -> Void
    let onRepair: () -> Void
    let onConnectionHelp: () -> Void
    @State private var readout = DeviceFirmwareReadout()
    var body: some View {
        Group {
            let _ = interfaceLocale
            // Ordinary users need only three things: whether it is connected, which firmware version, whether there is an update.
            // Device identifier, controller battery (the home page's top right already has it), and last received time are for troubleshooting and are shown only in developer mode.
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(CreatorCopy.overview)
                SVSettingsCard {
                    Group {
                        SVSettingsRow(title: CreatorCopy.connection) {
                            Text(readout.isConnected ? CreatorCopy.connected : CreatorCopy.disconnected)
                                .foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
                            if !readout.isConnected { SVSmallButton(title: AppCopy.connectionHelp, kind: .accent, action: onConnectionHelp) }
                        }
                        row(CreatorCopy.runningVersion, value: Self.shownVersion(readout.info?.firmwareVersion))
                        SVSettingsRow(title: CreatorCopy.firmwareOnlineStatus, hint: CreatorCopy.firmwareOneClickHint,
                                      hintBelow: true, showsDivider: developerMode || readout.isConnected) {
                            // When no device is connected the running version cannot be read and "whether there is an update" cannot be judged: show that connection is needed first and offer no update entry.
                            if readout.isConnected {
                                Text(firmwareStatusText).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
                                SVSmallButton(title: firmwareHasUpdate ? AppCopy.update : CreatorCopy.firmwareCheck, action: onFirmware)
                            } else {
                                Text(AppCopy.firmwareNeedsDevice).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
                            }
                        }
                        if readout.isConnected {
                            SVSettingsRow(title: AppCopy.repairTitle, showsDivider: developerMode) {
                                SVSmallButton(title: AppCopy.repairButton, action: onRepair)
                            }
                        }
                        if developerMode {
                            row(CreatorCopy.identifier, value: readout.info?.deviceID ?? CreatorCopy.notRetrieved)
                            SVSettingsRow(title: L10n.AppDevice.txPowerTitle) { TXPowerIndicator(coordinator: power) }
                            row(CreatorCopy.firmwareLastReceived,
                                value: readout.receivedAt?.formatted(date: .abbreviated, time: .shortened) ?? CreatorCopy.notRetrieved, last: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear { readout.receive(device.connectionState, isFirmwarePresented: isFirmwarePresented) }
        .task { await power.load() }
        .onChange(of: device.connectionState) { value in
            readout.receive(value, isFirmwarePresented: isFirmwarePresented)
        }
        .onChange(of: isFirmwarePresented) { presented in
            readout.receive(device.connectionState, isFirmwarePresented: presented)
        }
        .debugUIHotReloadable()
    }
    /// When the device reports no version it gives an empty string or `unknown`: both are shown as "Not available", and the placeholder word is not treated as a version number.
    private static func shownVersion(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty, raw.lowercased() != "unknown" else { return CreatorCopy.notRetrieved }
        return raw
    }

    private var firmwareHasUpdate: Bool {
        switch updateBadge.firmwarePlanStatus {
        case .update, .staging, .staged: true
        default: false
        }
    }

    private var firmwareStatusText: String {
        switch updateBadge.firmwarePlanStatus {
        case .update, .staging, .staged: CreatorCopy.firmwareDownloadAvailable
        case .upToDate: CreatorCopy.firmwareLatest
        case .requiresAppUpdate: CreatorCopy.firmwareRequiresAppUpdate
        case .failed: CreatorCopy.firmwareDownloadFailed
        default: CreatorCopy.firmwareNotCheckedStatus
        }
    }
    private func row(_ title: String, value: String, last: Bool = false) -> some View {
        SVSettingsRow(title: title, showsDivider: !last) {
            Text(value).foregroundStyle(Theme.Colors.textMuted).textSelection(.enabled).lineLimit(1)
        }
    }
}

/// Firmware update dialog host: shared by the Settings page and the shell badge (`SVDialog`, drawn at the window layer, can pop up detached from the Settings page's original position).
struct FirmwarePageView: View {

    @Environment(\.locale) private var interfaceLocale
    @StateObject private var model: ScreenFirmwareUpdateModel
    let onBack: () -> Void
    let onUpdateApp: () -> Void
    let device: DisplayCoordinator
    init(coordinator: DeviceFirmwareWorkflowCoordinator,
         remoteFlow: DeviceFirmwareRemoteUpdateFlow,
         device: DisplayCoordinator,
         isServiceActive: @escaping () -> Bool,
         onBack: @escaping () -> Void,
         onUpdateApp: @escaping () -> Void) {
        _model = StateObject(wrappedValue: ScreenFirmwareUpdateModel(
            coordinator: coordinator, remoteFlow: remoteFlow, isServiceActive: isServiceActive))
        self.onBack = onBack
        self.onUpdateApp = onUpdateApp
        self.device = device
    }
    var body: some View {
        Group {
            let _ = interfaceLocale
            FirmwarePageContent(model: model, device: device, onBack: onBack, onUpdateApp: onUpdateApp)
        }.debugUIHotReloadable()
    }
}

/// Software update dialog host: shared by the Settings page and the shell badge (`SVDialog`, drawn at the window layer, can pop up detached from the Settings page's original position).
struct SoftwareUpdatePageView: View {

    @Environment(\.locale) private var interfaceLocale
    @StateObject private var model: SoftwareUpdateModel
    let relaunch: () -> Void
    let onBack: () -> Void
    init(coordinator: SoftwareUpdateCoordinator,
         relaunch: @escaping () -> Void,
         onBack: @escaping () -> Void) {
        _model = StateObject(wrappedValue: SoftwareUpdateModel(coordinator: coordinator))
        self.relaunch = relaunch
        self.onBack = onBack
    }
    var body: some View {
        Group {
            let _ = interfaceLocale
            SoftwareUpdatePageContent(model: model, relaunch: relaunch, onBack: onBack)
        }.debugUIHotReloadable()
    }
}

/// Status word to the left of each Agent connection row's switch (final wording): the device dashboard has sessions of that Agent → "Connected · N sessions", otherwise → "Not detected".
/// It cannot be read before the dashboard snapshot is generated; no status word is written, and "Not detected" is not used as a stand-in.
private struct AgentSessionStatusWord: View {
    @ObservedObject var display: DisplayCoordinator
    let providers: Set<AgentProvider>

    var body: some View {
        if let cards = display.screenSnapshot.lastSnapshot?.taskBoard?.cards {
            let count = cards.filter { providers.contains($0.provider) }.count
            Text(count > 0 ? AppCopy.agentConnected(count) : AppCopy.agentNotDetected)
                .font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted).lineLimit(1)
        }
    }
}
