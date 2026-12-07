import SlashVibeDeviceProtocols
import AppKit
import SlashVibeApplication
import SwiftUI

struct StatusBarRootView: View {
    @AppStorage(AppLocale.preferenceKey, store: AppPreferenceStore.current) private var language = ""
    @State private var showsHelp = false
    @ObservedObject var power: TXPowerCoordinator
    let navigate: (AppMenuNavigation.Destination) -> Void
    let quitAction: () -> Void

    var body: some View {
        let _ = language
        VStack(alignment: .leading, spacing: 2) {
            if showsHelp {
                row(CreatorCopy.back, asset: nil, symbol: "chevron.left") { showsHelp = false }
                Divider().padding(.vertical, 3)
                row(CreatorCopy.rerun, asset: "NightGuide") { navigate(.rerun) }
                row("Email", asset: "NightEmail") { NSWorkspace.shared.open(SupportLinks.mailto) }
                row("Discord", asset: "NightHelp") { NSWorkspace.shared.open(SupportLinks.discord) }
                row(CreatorCopy.about, asset: "NightHelp") { navigate(.settings(.about)) }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        SVIcon(asset: "NightDevice", size: 14)
                        Text(power.hasVerifiedDeviceCommunication ? CreatorCopy.connected : CreatorCopy.disconnected)
                    }
                    if power.hasVerifiedDeviceCommunication, power.snapshot.power != nil {
                        TXPowerIndicator(coordinator: power)
                    } else {
                        Label(L10n.AppStatusBar.batteryUnavailable, systemImage: "battery.0percent")
                            .foregroundStyle(Theme.Colors.textMuted)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                Divider().padding(.vertical, 3)
                row(CreatorCopy.dashboard, asset: "NightHome") { navigate(.page(.home)) }
                row(CreatorCopy.records, asset: "NightRecords") { navigate(.page(.records)) }
                row(CreatorCopy.dictionary, asset: "NightDictionary") { navigate(.page(.dictionary)) }
                row(CreatorCopy.settings, asset: "NightSettings") { navigate(.settings(SettingsChapter.landing)) }
                row(L10n.AppStatusBar.menuHelp, asset: "NightHelp") { showsHelp = true }
                Divider().padding(.vertical, 3)
                row(L10n.AppStatusBar.menuQuit, asset: nil, action: quitAction)
            }
        }
        .font(Typography.geist(size: 14, weight: .regular))
        .foregroundStyle(Theme.Colors.textPrimary)
        .padding(6)
        .frame(width: 220)
        .background(Theme.Colors.mainBackground)
        .appLockedAppearance()
        .task {
            await power.load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                if power.snapshot.state != .available { await power.load() }
            }
        }
    }

    private func row(_ title: String, asset: String?, symbol: String = "power", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let asset {
                    SVIcon(asset: asset, size: 14)
                } else {
                    Image(systemName: symbol).font(.system(size: 13)).frame(width: 14)
                }
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.svSurface(6))
        .focusable(false)
    }
}
