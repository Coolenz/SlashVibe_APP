import SlashVibeApplication
import SwiftUI

/// Top layer of the main window: the avatar menu and all kinds of dialogs. Overlays close on a click outside and do not dim; dialogs dim and close with Esc.
struct ShellOverlayLayer: View {
    @EnvironmentObject private var appServices: AppServices
    @ObservedObject var router: ShellRouter
    let accountName: String
    let accountEmail: String?
    var isSignedIn = true
    var signIn = BrowserSignInSnapshot()
    var signInActions = BrowserSignInActions()
    let onSettings: () -> Void
    let onHelp: () -> Void
    let onUpdate: (UpdateBadgeKind) -> Void
    @State private var signingOut = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch router.overlay {
            case .accountMenu:
                popoverScrim
                AccountMenuPopover(
                    name: accountName, email: accountEmail,
                    onClose: router.dismiss, onSettings: onSettings,
                    onContact: { router.present(.contact) }, onHelp: onHelp,
                    onGettingStarted: { router.present(.rerunGuide) },
                    isSignedIn: isSignedIn, signIn: signIn, signInActions: signInActions,
                    onSignOut: { router.present(.signOut) })
                    // The menu header must overlap the sidebar account row pixel for pixel, so this row does not jump on expansion:
                    // the sidebar row's top-left is at (xxl + xs, 48), and the menu header is at (outer margin + overlay inner padding + xs, outer margin + overlay inner padding + xxs).
                    .padding(.leading, Theme.Spacing.xxl - AccountMenuPopover.surfacePadding)
                    .padding(.top, n(48) - AccountMenuPopover.surfacePadding - Theme.Spacing.xxs)
                    // Esc closes, consistent with the dropdown menu (the transparent hit layer cannot get keyboard focus, so onExitCommand does not fire).
                    .background(SVModalEscapeAnchor(onEscape: router.dismiss))
                    .transition(OverlayMotion.popover(from: .top, reduceMotion: reduceMotion))
            case .contact:
                SVDialog(title: CreatorCopy.contactUs, onClose: router.dismiss) {
                    ContactLinksView(onOpen: router.dismiss)
                } footer: {
                    SVOverlayButton(title: CreatorCopy.close, action: router.dismiss)
                }
                .transition(dialogTransition)
            case .signOut:
                SVDialog(title: L10n.AppMain.hostFooterLogout, subtitle: CreatorCopy.signOutHint, onClose: router.dismiss) {
                    EmptyView()
                } footer: {
                    SVOverlayButton(title: CreatorCopy.cancel, action: router.dismiss)
                    SVOverlayButton(title: L10n.AppMain.hostFooterLogout, kind: .danger, isBusy: signingOut) { signOut() }
                }
                .transition(dialogTransition)
            case .rerunGuide:
                SVDialog(title: CreatorCopy.rerun, subtitle: CreatorCopy.rerunConfirm, onClose: router.dismiss) {
                    EmptyView()
                } footer: {
                    SVOverlayButton(title: CreatorCopy.cancel, action: router.dismiss)
                    SVOverlayButton(title: CreatorCopy.rerun, kind: .primary) {
                        router.dismiss()
                        Task { await Task.yield(); appServices.onboarding.resetForRerun() }
                    }
                }
                .transition(dialogTransition)
            case nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // The transition of each overlay and dialog carries its own duration and easing (OverlayMotion); here route changes merely trigger the transition.
        .animation(reduceMotion ? nil : OverlayMotion.dialogIn, value: router.overlay)
    }

    private var dialogTransition: AnyTransition { OverlayMotion.dialog(reduceMotion: reduceMotion) }

    /// The transparent hit layer under overlays: a click outside closes, without dimming the page.
    private var popoverScrim: some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture { router.dismiss() }
    }

    private func signOut() {
        guard !signingOut else { return }
        signingOut = true
        Task {
            await Task.yield()
            do {
                try await appServices.credentials.logout()
            } catch {
                appServices.notices.postOperationFailure(
                    icon: .asset("V2Home"), source: L10n.AppMain.hostFooterLogout,
                    title: CreatorCopy.signOutFailed, detail: String(describing: error),
                    actions: [NoticeCenter.Action(title: L10n.Notices.Action.retry, isPrimary: true) { signOut() }])
            }
            signingOut = false
            router.dismiss()
        }
    }
}
