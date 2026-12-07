import AppKit
import SlashVibeDeviceProtocols
import Darwin
import SlashVibeInfrastructure
import SwiftUI

enum AppLaunchRoot<ProductionRoot> {
    case production(ProductionRoot)
    case testHost

    static func make(
        launchRole: AppLaunchRole,
        makeProductionRoot: () -> ProductionRoot
    ) -> AppLaunchRoot<ProductionRoot> {
        switch launchRole {
        case .production:
            return .production(makeProductionRoot())
        case .testHost:
            return .testHost
        }
    }
}

@main
struct SlashVibeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let ownedRuntime: AppOwnedRuntime<AppLaunchRoot<AppCompositionRoot>>

    private var root: AppCompositionRoot {
        guard case .production(let root) = ownedRuntime.root else {
            preconditionFailure("Test host must not access the production app composition")
        }
        return root
    }

    private var isProductionRuntime: Bool {
        if case .production = ownedRuntime.root {
            return true
        }
        return false
    }

    init() {
        if CommandLine.arguments.contains(ScreenRecordingPermissionManager.probeArgument) {
            Darwin.exit(ScreenRecordingPermissionManager.preflight() ? 0 : 1)
        }
        AppMenuComposition.configureSystemMenus()
        BundledInterfaceFonts.register()
        let launchRole = AppLaunchContext.launchRole
        do {
            guard let ownedRuntime = try AppSingletonGate().prepareForLaunch(
                launchRole: launchRole,
                bundleIdentifier: Bundle.main.bundleIdentifier,
                makeRoot: {
                    AppLaunchRoot.make(launchRole: launchRole) {
                        AppCompositionRoot(launchRole: launchRole)
                    }
                }
            ) else {
                Darwin.exit(EXIT_SUCCESS)
            }
            self.ownedRuntime = ownedRuntime
        } catch {
            fatalError("Cannot acquire SlashVibe app runtime ownership: \(error)")
        }
        switch launchRole {
        case .production:
            #if DEBUG
            DebugUIHotReloadComposition.start()
            #endif
            SlashVibeLog.log(
                "bundlePath=\(Bundle.main.bundlePath) bundleID=\(Bundle.main.bundleIdentifier ?? "nil") trusted=\(AccessibilityPermissionManager.isTrusted()) packaged=\(AppBundleIdentity.isPackagedApp)",
                category: .ui
            )
        case .testHost:
            break
        }
    }

    var body: some Scene {
        MenuBarExtra {
            if isProductionRuntime {
                StatusBarExtraContent(root: root)
            } else {
                EmptyView()
            }
        } label: {
            if isProductionRuntime {
                MenuBarSessionLabel(notices: root.appServices.notices)
                    .background(HomeAutoOpener())
            } else {
                EmptyView()
            }
        }
        .menuBarExtraStyle(.window)

        Window(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as! String, id: AppWindowID.home) {
            if isProductionRuntime {
                homeWindowContent
            } else {
                EmptyView()
            }
        }
        .defaultSize(
            width: Theme.Layout.defaultWindowWidth,
            height: Theme.Layout.defaultWindowHeight
        )
        .windowStyle(.hiddenTitleBar)

        .commands { AppMenuCommands() }

    }

    @ViewBuilder
    private var homeWindowContent: some View {
        AppRootView()
            .environmentObject(root.appServices)
            .frame(
                minWidth: Theme.Layout.minWindowWidth,
                minHeight: Theme.Layout.minWindowHeight
            )
            .background(HomeWindowConfigurator())
            .openHomeWindowOnRequest()
    }
}

/// Opens the home window once on cold launch.
///
/// `MenuBarExtra`'s label mounts as soon as the menu bar icon appears, so this is the
/// earliest reliable SwiftUI surface that can call `openWindow`. The notification path
/// (`HomeWindowOpener`) only works after a view with `openHomeWindowOnRequest` has mounted,
/// which does not happen on cold launch before any window/popover is shown.
private struct HomeAutoOpener: View {
    @Environment(\.locale) private var interfaceLocale
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = interfaceLocale
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                guard let shell = ApplicationShell.current, !shell.didAutoOpenHomeWindow else { return }
                shell.markAutoOpenedHomeWindow()
                // Skip during XCTest runs: the test host launches the full app, which would
                // auto-open the home window and perturb shell/activation-policy tests.
                guard AppLaunchContext.launchRole == .production else { return }
                #if DEBUG
                // Skip under a debug input launch: it is driven from outside, and nobody is at the app's windows.
                guard !DebugDeviceInputComposition.isEnabled else { return }
                #endif
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: AppWindowID.home)
            }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard AppLaunchContext.launchRole == .production else { return }
        ApplicationShell.current?.finishLaunching()
        TextFieldBlankClickResigner.install()
        AppLaunchContext.presentMislaunchAlertIfNeeded()
        // Home window auto-open is handled by `HomeAutoOpener` mounted on the MenuBarExtra label,
        // which is the earliest reliable SwiftUI surface with `@Environment(\.openWindow)`.
    }

    /// The "Open SlashVibe" button on the browser sign-in callback page: the system brings the app to the front through LaunchServices, and this only opens the main window.
    /// Only `slashvibe://open` is recognized; other links do nothing, so a web page cannot use this protocol to trigger other actions.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard AppLaunchContext.launchRole == .production,
              urls.contains(where: { $0.absoluteString == BrowserSignInConfiguration.appLink }) else { return }
        HomeWindowOpener.requestOpen()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard AppLaunchContext.launchRole == .production else { return false }
        if !flag {
            HomeWindowOpener.requestOpen()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppLaunchContext.launchRole == .production else { return .terminateNow }
        return ApplicationShell.current?.shouldTerminateApplication() ?? .terminateNow
    }
}
