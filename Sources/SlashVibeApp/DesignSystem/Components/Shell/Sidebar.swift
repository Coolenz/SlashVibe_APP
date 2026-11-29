import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SwiftUI

/// Main-window sidebar (design spec Page v2 "Shared · Sidebar"): account row, three core pages, plugin group.
/// The avatar menu is drawn by `AppShellView` as a window-level overlay above the sidebar; here only the open action is sent.
struct Sidebar: View {

    @Environment(\.locale) private var interfaceLocale
    @EnvironmentObject private var appServices: AppServices
    @ObservedObject var plugins: DevicePluginStore
    let accountDisplayName: String
    var isSigningIn = false
    @Binding var selectedNavItem: NavItemID
    @Binding var selectedPlugin: String?
    var isAccountMenuOpen = false
    var onAccountMenu: () -> Void = {}

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: 0) {
            SidebarAccountRow(name: accountDisplayName, isOpen: isAccountMenuOpen, isBusy: isSigningIn,
                              onOpen: onAccountMenu)
                .padding(.leading, Theme.Spacing.xs)
                .padding(.bottom, Theme.Spacing.xxl)

            VStack(spacing: Theme.Spacing.md) {
                nav(.home, title: CreatorCopy.dashboard, icon: "V2Home")
                nav(.records, title: CreatorCopy.records, icon: "V2Records")
                nav(.dictionary, title: CreatorCopy.dictionary, icon: "V2Dictionary")
            }

            Text(AppCopy.pluginsGroup)
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
                .padding(.horizontal, Theme.Spacing.xs).padding(.top, Theme.Spacing.xxl).padding(.bottom, Theme.Spacing.sm)

            VStack(spacing: Theme.Spacing.md) {
                ForEach(plugins.pagePlugins, id: \.manifest.id) { status in
                    PluginSidebarItem(status: status,
                                      isSelected: selectedNavItem == .plugin && selectedPlugin == status.manifest.id) {
                        selectedPlugin = status.manifest.id
                        selectedNavItem = .plugin
                    }
                }
                // "Plugin Management" is permanently at the end of the plugin group: install/uninstall, enable/disable, configuration, logs.
                SVSidebarItem(title: AppCopy.managePlugins, icon: "V2Grid", isSelected: selectedNavItem == .plugins,
                                 muted: selectedNavItem != .plugins) {
                    selectedNavItem = .plugins
                }
            }

            Spacer(minLength: n(24))
        }
        .padding(.leading, Theme.Spacing.xxl).padding(.trailing, Theme.Spacing.xxl)
        .padding(.top, n(48)).padding(.bottom, Theme.Spacing.xxl)
        .frame(width: Theme.Layout.sidebarWidth)
        .background(Theme.Colors.shellBackground)
    }

    private func nav(_ item: NavItemID, title: String, icon: String) -> some View {
        SVSidebarItem(title: title, icon: icon, isSelected: selectedNavItem == item) {
            selectedNavItem = item
        }
    }
}

/// Avatar, name, and dropdown arrow. While sign-in is in progress and the menu is collapsed, the arrow's position is replaced by a spinner.
struct SidebarAccountRow: View {
    let name: String
    var isOpen = false
    var isBusy = false
    var onOpen: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    var body: some View {
        // The whole row is one button: the avatar, name, blank space in the middle, and the arrow can all open the avatar menu; the row height of 27 is short of 32, so the click area extends above and below.
        Button(action: onOpen) {
            HStack(spacing: Theme.Spacing.md) {
                LogoMark(size: n(26))
                Text(name)
                    .font(Typography.sectionTitle()).tracking(n(0.4))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                SVIcon(asset: "V2ChevronDown", size: n(20))
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    // Same curve as the avatar menu expansion: the arrow in the menu header rotates by expansion progress, so the two arrows have the same angle frame by frame.
                    .animation(OverlayMotion.disclosure(expanding: isOpen, reduceMotion: reduceMotion), value: isOpen)
                    // The arrow stays in place and is merely not shown: when the menu expands again it still rotates along the same curve, lining up with the arrow in the menu header.
                    .opacity(showsSpinner ? 0 : 0.4)
                    .overlay { if showsSpinner { SVBusyIndicator() } }
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.Colors.inkSecondaryStrong)
            .frame(height: n(27))
            .padding(.vertical, hitOutset)
            .contentShape(Rectangle())
        }
        .buttonStyle(.svText)
        .padding(.vertical, -hitOutset)
        .accessibilityLabel(AppCopy.accountMenu)
    }

    /// Click area at least 32pt tall: the amount extended above and below.
    private var hitOutset: CGFloat { max(0, (32 - n(27)) / 2) }

    private var showsSpinner: Bool { isBusy && !isOpen }
}

/// A plugin in the sidebar: the icon comes from the plugin package, and the badge is set by the plugin's `sv.sidebar.setBadge`.
private struct PluginSidebarItem: View {
    let status: DevicePluginStatus
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.md) {
                PluginIcon(status: status, size: Theme.Layout.night(20))
                Text(status.manifest.page?.title ?? status.manifest.displayName)
                    .font(Typography.sectionTitle(.regular)).tracking(Theme.Layout.night(0.32))
                    .lineLimit(1)
                Spacer(minLength: Theme.Layout.night(4))
                if status.engineIssue != nil || status.process == .launchFailed {
                    Circle().fill(Theme.Colors.warning).frame(width: 6, height: 6)
                        .accessibilityLabel(AppCopy.pluginNeedsAttention)
                } else if let badge = status.badge {
                    // A numeric badge (pending count) uses the accent color; descriptive badges such as time use gray text (design spec Meeting "14:00").
                    Text(badge).font(Typography.caption()).monospacedDigit()
                        .foregroundStyle(Int(badge) != nil ? Theme.Colors.accentGreen : Theme.Colors.textMuted)
                }
            }
            .foregroundStyle(isSelected ? Theme.Colors.navSelectedText : Theme.Colors.inkSecondaryStrong)
            .padding(.horizontal, Theme.Spacing.xs).frame(height: Theme.Layout.night(30))
            .background(isSelected ? Theme.Colors.navSelectedPillFill : (isHovered ? Theme.Colors.hoverFill : .clear),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .contentShape(Rectangle())
        }
        .buttonStyle(.svPress)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
