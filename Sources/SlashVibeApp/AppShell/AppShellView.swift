import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SwiftUI

struct AppShellView: View {

    @Environment(\.locale) private var interfaceLocale
    @EnvironmentObject private var appServices: AppServices

    @ObservedObject private var menuNavigation = AppMenuNavigation.shared
    @Environment(\.shellRouter) private var injectedRouter
    private var router: ShellRouter {
        guard let injectedRouter else { preconditionFailure("AppShellView requires \\.shellRouter from AppRootView") }
        return injectedRouter
    }
    @State private var selectedNavItem = NavItemID.home
    @State private var selectedPlugin: String?
    @State private var requestedRecordID: UUID?
    @State private var showSettings = false
    @State private var settingsAnchor = SettingsChapter.landing
    @State private var presentedUpdateDialog: UpdateBadgeKind?
    @State private var accountName = ""

    init(initialNavItem: NavItemID = .home, initialPlugin: String? = nil) {
        _selectedNavItem = State(initialValue: initialNavItem)
        _selectedPlugin = State(initialValue: initialPlugin)
    }

    var body: some View {
        let _ = interfaceLocale
        Group {
            if showSettings {
                SettingsContinuousView(initialChapter: settingsAnchor) { showSettings = false }
                    .id(settingsAnchor)
            } else {
                mainShell
            }
        }
        .appLockedAppearance()
        .allowsHitTesting(presentedUpdateDialog == nil)
        // The error floating window sits below dialogs: when a dialog is open it covers the window, so it does not steal the dialog's buttons.
        .overlay(alignment: .topTrailing) {
            GeometryReader { proxy in
                FloatingNoticeStack(center: appServices.notices,
                                    mainWidth: max(0, proxy.size.width - Theme.Layout.sidebarWidth))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .background(MainWindowVisibilityReporter { appServices.notices.setWindowVisible($0) })
        .onAppear { appServices.notices.setVisiblePage(noticePage) }
        .onChange(of: noticePage) { appServices.notices.setVisiblePage($0) }
        .overlay {
            ShellOverlayLayer(router: router, accountName: accountName,
                accountEmail: appServices.credentials.accountEmail,
                isSignedIn: appServices.credentials.isLoggedIn,
                signIn: appServices.credentials.signIn,
                signInActions: BrowserSignInActions(appServices.credentials),
                onSettings: { router.dismiss(); openSettings(SettingsChapter.landing) },
                onHelp: { router.dismiss(); openSettings(.about) },
                onUpdate: { router.dismiss(); presentedUpdateDialog = $0 })
                .id(interfaceLocale.identifier)
            if let updateDialog = presentedUpdateDialog {
                updateDialogPage(updateDialog)
            }
        }
        .onAppear { applyMenuNavigation(); presentAccountMenuIfRequested() }
        // objectWillChange fires before `signIn` is assigned; defer to the next turn so the new state can be read.
        .onReceive(appServices.credentials.objectWillChange) { _ in
            Task { @MainActor in presentAccountMenuIfRequested() }
        }
        .onReceive(menuNavigation.$destination) { _ in
            Task { @MainActor in applyMenuNavigation() }
        }
    }

    private var mainShell: some View {
        HStack(spacing: 0) {
            ShellSidebar(
                router: router,
                plugins: appServices.devicePluginStore,
                accountDisplayName: accountName,
                isSigningIn: appServices.credentials.signIn.status.isInProgress,
                selectedNavItem: $selectedNavItem,
                selectedPlugin: $selectedPlugin
            )

            MainPanel {
                GeometryReader { proxy in
                    navContent(contentWidth: proxy.size.width)
                }
                // The page is rebuilt when the UI language changes: most strings on the page are read directly as strings and do not refresh with the locale environment.
                .id(interfaceLocale.identifier)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Colors.shellBackground)
        // The update reminder overlay is attached to the window shell, not inside the sidebar layout: bubble size and show/hide do not affect the sidebar column width.
        .overlay(alignment: .bottomLeading) {
            UpdateNoticeOverlay { presentedUpdateDialog = $0 }
        }
        .appLockedAppearance()

        .onAppear {
            syncAccountName()
        }
        .onReceive(appServices.credentials.objectWillChange) { _ in
            guard !showSettings else { return }
            syncAccountName()
        }
        .onChange(of: showSettings) { isPresented in
            if !isPresented {
                syncAccountName()
            }
        }
    }

    @ViewBuilder
    private func navContent(contentWidth: CGFloat) -> some View {
        switch selectedNavItem {
        case .home:
            DashboardPageView(
                coordinator: appServices.dictationHistory,
                dictionary: appServices.userDictionary,
                device: appServices.displayCoordinator,
                homeStats: appServices.homeStats,
                contentWidth: contentWidth,
                onNavigate: { selectedNavItem = $0 },
                onViewRecord: { requestedRecordID = $0; selectedNavItem = .records }
            )
        case .dictionary:
            DictionaryPageView(
                coordinator: appServices.userDictionary,
                contentWidth: contentWidth
            )
        case .records:
            RecordsPageView(
                coordinator: appServices.dictationHistory,
                model: appServices.recordsPageModel,
                contentWidth: contentWidth,
                requestedRecordID: requestedRecordID
            )
        case .plugin:
            PluginPageRoute(store: appServices.devicePluginStore, selected: selectedPlugin) {
                selectedNavItem = .plugins
            }
        case .plugins:
            PluginsPageView(coordinator: appServices.devicePlugins, micAccess: appServices.deviceMicAccess,
                            store: appServices.devicePluginStore,
                            notices: appServices.notices,
                            resources: appServices.devicePluginResources,
                            onOpenPage: { pluginID in
                                selectedPlugin = pluginID
                                selectedNavItem = .plugin
                            })
        }
    }

    /// Identifier of the current page in the error floating window: a problem this page is already showing is not shown again.
    private var noticePage: String {
        if showSettings { return NoticePage.settings }
        switch selectedNavItem {
        case .home: return NoticePage.home
        case .dictionary: return NoticePage.dictionary
        case .records: return NoticePage.records
        case .plugins: return NoticePage.plugins
        case .plugin: return NoticePage.plugin(selectedPlugin ?? "")
        }
    }

    private func applyMenuNavigation() {
        guard let destination = menuNavigation.destination else { return }
        switch destination {
        case .page(let page):
            selectedNavItem = page
            showSettings = false
        case .settings(let chapter):
            openSettings(chapter)
        case .rerun:
            router.present(.rerunGuide)
        #if DEBUG
        case .preview, .diagnostics:
            return
        #endif
        }
        menuNavigation.destination = nil
    }

    private func openSettings(_ chapter: SettingsChapter) {
        router.dismiss()
        settingsAnchor = chapter
        showSettings = true
    }

    /// Upgrade dialog opened directly from the sidebar update badge: an app badge opens software update, a firmware badge opens firmware update;
    /// the firmware requiresAppUpdate phase switches to the software update dialog.
    @ViewBuilder
    private func updateDialogPage(_ kind: UpdateBadgeKind) -> some View {
        switch kind {
        case .app:
            SoftwareUpdatePageView(coordinator: appServices.softwareUpdateCoordinator,
                relaunch: { appServices.requestRelaunch?() },
                onBack: { presentedUpdateDialog = nil })
        case .firmware:
            FirmwarePageView(coordinator: appServices.deviceFirmwareWorkflowCoordinator,
                remoteFlow: appServices.deviceFirmwareRemoteUpdateFlow,
                device: appServices.displayCoordinator,
                isServiceActive: { appServices.credentials.isLoggedIn },
                onBack: { presentedUpdateDialog = nil },
                onUpdateApp: { presentedUpdateDialog = .app })
        }
    }

    /// Sign-in has a result (browser redirected back, or timed out), or the business side requests sign-in: expand the avatar menu so the user sees it.
    /// The settings page has no avatar menu; the result is shown on the row clicked in settings.
    private func presentAccountMenuIfRequested() {
        guard appServices.credentials.takeAccountMenuRequest(), !showSettings else { return }
        router.present(.accountMenu)
    }

    /// When not signed in, the account row shows the product name, not "Sign in" or "Not signed in".
    private func syncAccountName() {
        let credentials = appServices.credentials
        accountName = credentials.isLoggedIn
            ? credentials.accountDisplayName ?? L10n.AppMain.hostAccountFallback
            : Self.productName
    }

    private static let productName = "SlashVibe"
}

/// The currently selected plugin page; it only lands on a plugin that is enabled and has pages (the same set as the sidebar).
/// If the plugin being viewed is disabled or uninstalled: go back to the plugin management page; if it is not in the entry set, show an explanation instead of a blank page.
private struct PluginPageRoute: View {
    @ObservedObject var store: DevicePluginStore
    let selected: String?
    let onManage: () -> Void

    var body: some View {
        let entries = store.pagePlugins
        Group {
            if let status = Self.resolve(selected, in: entries) {
                PluginPageHost(status: status, coordinator: store.coordinator, onManage: onManage)
            } else {
                Text(AppCopy.pluginUnavailable)
                    .font(Typography.body()).foregroundStyle(Theme.Colors.textMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.Colors.mainBackground)
            }
        }
        // Only jump away on "was there a moment ago, gone now": before the first snapshot arrives the set is empty, which must not be treated as disabled.
        .onChange(of: entries.map(\.manifest.id)) { ids in
            if let shown = selected ?? previousIDs.first, previousIDs.contains(shown), !ids.contains(shown) {
                onManage()
            }
            previousIDs = ids
        }
        .onAppear { previousIDs = entries.map(\.manifest.id) }
    }

    @State private var previousIDs: [String] = []

    /// When no plugin is specified, land on the first entry; if one is specified but is not in the entry set, do not substitute another.
    private static func resolve(_ selected: String?, in entries: [DevicePluginStatus]) -> DevicePluginStatus? {
        guard let selected else { return entries.first }
        return entries.first { $0.manifest.id == selected }
    }
}

/// Only the sidebar refreshes with the avatar menu toggle (arrow direction); the rest of the shell does not redraw.
private struct ShellSidebar: View {
    @ObservedObject var router: ShellRouter
    let plugins: DevicePluginStore
    let accountDisplayName: String
    let isSigningIn: Bool
    @Binding var selectedNavItem: NavItemID
    @Binding var selectedPlugin: String?

    var body: some View {
        Sidebar(
            plugins: plugins,
            accountDisplayName: accountDisplayName,
            isSigningIn: isSigningIn,
            selectedNavItem: $selectedNavItem,
            selectedPlugin: $selectedPlugin,
            isAccountMenuOpen: router.overlay == .accountMenu,
            onAccountMenu: { router.toggle(.accountMenu) }
        )
    }
}
