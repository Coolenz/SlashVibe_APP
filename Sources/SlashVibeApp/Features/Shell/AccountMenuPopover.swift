import SwiftUI

/// Avatar menu (design mock "Avatar menu expanded"): expands in place on the account row, width 238, left-aligned with the sidebar content.
/// When not signed in, clicking "Sign in" does not collapse the menu, and the area below the divider is replaced by the sign-in process (`AccountMenuSignInPanel`).
struct AccountMenuPopover: View {
    let name: String
    let email: String?
    let onClose: () -> Void
    let onSettings: () -> Void
    let onContact: () -> Void
    let onHelp: () -> Void
    let onGettingStarted: () -> Void
    let isSignedIn: Bool
    var signIn = BrowserSignInSnapshot()
    var signInActions = BrowserSignInActions()
    let onSignOut: () -> Void
    @AppStorage(AppAppearance.preferenceKey, store: AppPreferenceStore.current) private var appearance = AppAppearance.Selection.dark.rawValue
    @Environment(\.popoverPresentation) private var presentation

    /// Default inner padding of `SVPopoverSurface`; the outer layer aligns the header to the sidebar account row according to it.
    static let surfacePadding: CGFloat = 6
    /// Width of the header (avatar, name, arrow), the same width as the sidebar account row: sidebar width − xxl on both sides − account row left inner padding xs.
    static let headerContentWidth = Theme.Layout.sidebarWidth - 2 * Theme.Spacing.xxl - Theme.Spacing.xs

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    var body: some View {
        SVPopoverSurface(padding: Self.surfacePadding) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Button(action: onClose) {
                    HStack(spacing: Theme.Spacing.md) {
                        LogoMark(size: n(26))
                        Text(name).font(Typography.sectionTitle()).tracking(n(0.4))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        // Overlaps the sidebar account row's arrow at the same position: rotates from pointing down to pointing up by expansion progress, and reverses on collapse.
                        SVIcon(asset: "V2ChevronDown", size: n(20))
                            .rotationEffect(.degrees(180 * (presentation ?? 1))).opacity(0.4)
                    }
                    .frame(width: Self.headerContentWidth)
                    .foregroundStyle(Theme.Colors.inkSecondaryStrong)
                    .padding(.leading, Theme.Spacing.xs).padding(.trailing, Theme.Spacing.xs).frame(height: n(27)).padding(.top, Theme.Spacing.xxs)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.svText)
                .accessibilityLabel(AppCopy.accountMenu)
                .accessibilityAddTraits(.isSelected)
                if showsSessionExpired {
                    accountLine(AppCopy.signInSessionExpired, color: Theme.Colors.warning)
                } else if let email {
                    accountLine(email, color: Theme.Colors.textMuted)
                }
                SVPopoverMenuSeparator()
                if isSignedIn || signIn.status == .idle { menuItems } else {
                    AccountMenuSignInPanel(status: signIn.status, actions: signInActions)
                }
            }
            // Width takes the larger of the header and each row's ideal width: the header has fixed width, and the menu is at least as wide as it; when some row's copy is longer (English
            // "Appearance" plus a segmented control) the menu grows to the right and the header still overlaps the sidebar account row in place. The whole block must not be given a fixed width —
            // when content exceeds the fixed width it overflows centered and the header shifts left with it.
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(AppCopy.accountMenu)
    }

    private var showsSessionExpired: Bool { !isSignedIn && signIn.sessionExpired }

    /// A line of small text below the name (email, or "Sign-in expired"), with its left edge aligned to the name.
    private func accountLine(_ text: String, color: Color) -> some View {
        Text(text).font(Typography.caption())
            .foregroundStyle(color)
            .lineLimit(1).truncationMode(.middle)
            .frame(width: Self.headerContentWidth - n(26) - Theme.Spacing.md, alignment: .leading)
            .padding(.leading, Theme.Spacing.xs + n(26) + Theme.Spacing.md).padding(.top, Theme.Spacing.xs).padding(.bottom, Theme.Spacing.xxs)
    }

    @ViewBuilder
    private var menuItems: some View {
        // No item is pre-highlighted on open: only the row under the mouse hover has a background.
        SVPopoverMenuItem(title: CreatorCopy.settings, icon: "V2Settings", action: onSettings)
        SVPopoverMenuItem(title: AppCopy.appearance, icon: "V2Moon") {
            SVSegmented(options: [(AppAppearance.Selection.dark.rawValue, AppCopy.appearanceDark),
                                  (AppAppearance.Selection.light.rawValue, AppCopy.appearanceLight)],
                        selection: $appearance)
        }
        SVPopoverMenuSeparator()
        SVPopoverMenuItem(title: CreatorCopy.contactUs, icon: "V2Mail", action: onContact)
        SVPopoverMenuItem(title: AppCopy.help, icon: "V2Help", action: onHelp)
        SVPopoverMenuItem(title: CreatorCopy.gettingStarted, icon: "V2Book", action: onGettingStarted)
        SVPopoverMenuSeparator()
        if isSignedIn {
            SVPopoverMenuItem(title: AppCopy.signOut, icon: "V2Logout", action: onSignOut)
        } else {
            SVPopoverMenuItem(title: signIn.sessionExpired ? AppCopy.signInAgain : AppCopy.signIn, icon: "V2User",
                       action: signInActions.begin)
        }
    }
}

extension View {
    /// Day-mode link: black text with a 2pt neon-green underline (the design mock's `.db-lnk` day rule); night mode uses green text only.
    func v2LinkUnderline() -> some View { modifier(SVLinkUnderline()) }
}

private struct SVLinkUnderline: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if colorScheme == .light {
                Rectangle().fill(Theme.Colors.accentFill).frame(height: nightScaled(2)).offset(y: nightScaled(3))
            }
        }
    }
}
