import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

struct AppRootView: View {
    @ObserveDebugUIHotReload private var uiHotReload
    @EnvironmentObject private var appServices: AppServices
    @ObservedObject private var menuNavigation = AppMenuNavigation.shared
    @AppStorage(AppLocale.preferenceKey, store: AppPreferenceStore.current) private var language = ""
    /// Holds it without subscribing: toggling the overlay must not redraw the whole window root view.
    @State private var nextRouter = ShellRouter()

    var body: some View {
        Group {
            SlashVibeBreakpointReader { breakpoint in
                AppCanvas {
                    #if DEBUG
                    if let preview = ProcessInfo.processInfo.environment["SLASHVIBE_UI_PREVIEW"] {
                        creatorPreview(preview)
                    } else if let raw = ProcessInfo.processInfo.environment["SLASHVIBE_ONBOARDING_PREVIEW"],
                       let index = Int(raw), let step = DeviceTutorialCoordinator.Step(rawValue: index) {
                        OnboardingFlowView(store: appServices.onboarding, previewStep: step)
                    } else {
                        appContent
                    }
                    #else
                    appContent
                    #endif
                }
                .environment(\.slashVibeBreakpoint, breakpoint)
                .scrollsOnlyWhenOverflowing()
            }
            .ignoresSafeArea(.container, edges: .top)
            .appLockedAppearance()
            .environmentObject(appServices)
            .environmentObject(nextRouter)
            .environment(\.shellRouter, nextRouter)
            .onReceive(menuNavigation.$destination) { destination in
                guard destination == .rerun, !appServices.onboarding.isCompleted else { return }
                Task { @MainActor in
                    if menuNavigation.destination == .rerun { menuNavigation.destination = nil }
                }
            }
            .onChange(of: language) { _ in
                // Plugin web pages follow the UI language.
                Task { await appServices.devicePlugins.setLanguage(AppLocale.resolvedIdentifier) }
            }
        }.debugUIHotReloadable()
    }
    #if DEBUG
    @ViewBuilder private func creatorPreview(_ page: String) -> some View {
        Group {
            switch page {
            case let value where value.hasPrefix("settings:"):
                SettingsContinuousView(initialChapter: SettingsChapter(rawValue: String(value.dropFirst(9))) ?? .account, onBack: {})
            case "settings": SettingsContinuousView(initialChapter: .account, onBack: {})
            case "voice-capsule": VoiceCapsulePreviewView()
            default:
                if page.hasPrefix("plugin:") {
                    AppShellView(initialNavItem: .plugin, initialPlugin: String(page.dropFirst(7)))
                } else {
                    AppShellView(initialNavItem: NavItemID(rawValue: page) ?? .home)
                }
            }
        }
        .overlay {
            GeometryReader { geometry in
                Text("UI Preview · \(page) · \(Int(geometry.size.width)) × \(Int(geometry.size.height)) pt")
                    .font(Typography.symbol(.micro)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .top).padding(.top, Theme.Spacing.xs)
            }.allowsHitTesting(false)
        }
    }
    #endif
    /// Enters onboarding / the main UI even when not signed in; the sign-in entry is at the account position in the sidebar.
    @ViewBuilder private var appContent: some View {
        if !appServices.onboarding.isCompleted,
           case .settings(let chapter) = menuNavigation.destination {
            SettingsContinuousView(initialChapter: chapter) { menuNavigation.destination = nil }
        } else {
            routedContent
        }
    }
    @ViewBuilder private var routedContent: some View {
        #if DEBUG
        if menuNavigation.destination == .diagnostics {
            VStack {
                Button(CreatorCopy.back) { menuNavigation.destination = nil }
                ScrollView {
                    SettingsDeviceSection(
                        audioInputSettings: appServices.audioInputSettings,
                        audioInputRoutingDiagnostics: appServices.audioInputRoutingDiagnostics,
                        screenSettingsCoordinator: appServices.screenSettingsCoordinator,
                        wirelessHallCoordinator: appServices.wirelessHallCoordinator,
                        initializationCoordinator: appServices.deviceInitializationCoordinator,
                        txPowerCoordinator: appServices.txPowerCoordinator,
                        screenBoardLEDCoordinator: appServices.screenBoardLEDCoordinator
                    ).padding(Theme.Spacing.xxl)
                }
            }
        } else if menuNavigation.destination == .preview {
            VStack {
                Button(CreatorCopy.back) { menuNavigation.destination = nil }
                VoiceCapsulePreviewView()
            }
        } else {
            OnboardingRouteView(onboarding: appServices.onboarding)
        }
        #else
        OnboardingRouteView(onboarding: appServices.onboarding)
        #endif
    }

}

/// Two-state routing after sign-in: onboarding finished -> main UI; not finished -> post-sign-in onboarding wizard.
/// Observes the onboarding store directly, so it switches to the main UI the moment onboarding completes.
private struct OnboardingRouteView: View {
    @ObservedObject var onboarding: OnboardingStateStore
    @EnvironmentObject private var appServices: AppServices

    var body: some View {
        Group {
            if onboarding.isCompleted {
                AppShellView()
            } else {
                OnboardingFlowView(store: onboarding)
            }
        }.debugUIHotReloadable()
    }
}
