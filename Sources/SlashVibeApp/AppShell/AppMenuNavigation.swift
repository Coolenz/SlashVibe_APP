import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

@MainActor
final class AppMenuNavigation: ObservableObject {
    static let shared = AppMenuNavigation()
    enum Destination: Equatable {
        case page(NavItemID)
        case settings(SettingsChapter)
        case rerun
        #if DEBUG
        case preview
        case diagnostics
        #endif
    }
    @Published var destination: Destination?

    func open(_ destination: Destination) {
        self.destination = destination
        HomeWindowOpener.requestOpen()
    }
}

struct AppMenuCommands: Commands {
    @AppStorage(AppLocale.preferenceKey, store: AppPreferenceStore.current) private var language = ""
    @ObservedObject private var deviceWindow = DeviceWindowPresence.shared

    var body: some Commands {
        let _ = language
        CommandGroup(replacing: .appInfo) {
            Button(CreatorCopy.about) { AppMenuNavigation.shared.open(.settings(.about)) }
        }
        CommandGroup(replacing: .appSettings) {
            Button(L10n.AppStatusBar.menuSettings) { AppMenuNavigation.shared.open(.settings(SettingsChapter.landing)) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .appTermination) {
            Button(L10n.AppStatusBar.menuQuit) { ApplicationShell.current?.quit() }
                .keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(replacing: .textEditing) {
            Button(L10n.AppStatusBar.menuEmoji) { NSApp.orderFrontCharacterPalette(nil) }
        }
        CommandGroup(before: .toolbar) {
            Button(L10n.AppMain.hostNavHome) { AppMenuNavigation.shared.open(.page(.home)) }
                .keyboardShortcut("1", modifiers: .command)
            Button(CreatorCopy.records) { AppMenuNavigation.shared.open(.page(.records)) }
                .keyboardShortcut("2", modifiers: .command)
            Button(CreatorCopy.dictionary) { AppMenuNavigation.shared.open(.page(.dictionary)) }
                .keyboardShortcut("3", modifiers: .command)
            Button(AppCopy.managePlugins) { AppMenuNavigation.shared.open(.page(.plugins)) }
                .keyboardShortcut("4", modifiers: .command)
            Divider()
        }
        CommandGroup(before: .windowList) {
            Button("SlashVibe") { HomeWindowOpener.requestOpen() }
            if deviceWindow.isEnabled {
                Button(AppCopy.deviceWindowMenu) { DeviceWindowPanel.shared.show() }
            }
        }
        CommandGroup(replacing: .help) {
            Button(CreatorCopy.rerun) { AppMenuNavigation.shared.open(.rerun) }
            Divider()
            Button(CreatorCopy.contactEmail) { NSWorkspace.shared.open(SupportLinks.mailto) }
            Button("Discord") { NSWorkspace.shared.open(SupportLinks.discord) }
            Divider()
            Button(L10n.AppStatusBar.menuPrivacy) {
                NSWorkspace.shared.open(SupportLinks.privacy)
            }
        }
        #if DEBUG
        CommandMenu(L10n.AppStatusBar.menuDevelopment) {
            Button(L10n.AppStatusBar.menuDiagnostics) { AppMenuNavigation.shared.open(.diagnostics) }
            Button(L10n.AppStatusBar.menuPreview) { AppMenuNavigation.shared.open(.preview) }
        }
        #endif
    }
}
