import SlashVibeApplication
import SwiftUI

// A chapter of the design mock Page v2 Settings page. The account name and email are real data.

/// Account: profile (real) + sign in / sign out.
struct SettingsAccountChapter: View {
    @EnvironmentObject private var appServices: AppServices
    @EnvironmentObject private var router: ShellRouter

    var body: some View {
        if appServices.credentials.isLoggedIn { signedIn } else { signedOut }
    }

    /// The Settings page has no avatar menu, so the sign-in process is in this row: the title and description are replaced by the process, and the right side is replaced by the matching button.
    private var signedOut: some View {
        let status = appServices.credentials.signIn.status
        let actions = BrowserSignInActions(appServices.credentials)
        return VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SVSettingsGroupLabel(AppCopy.accountManagement)
            SVSettingsCard {
                SVSettingsRow(title: status.copy?.title ?? AppCopy.signInTitle,
                              hint: status.copy?.detail ?? AppCopy.signInHint, hintBelow: true,
                              showsDivider: false) {
                    HStack(spacing: Theme.Spacing.sm) { signInControls(status, actions) }
                }
            }
        }
    }

    @ViewBuilder
    private func signInControls(_ status: BrowserSignInStatus, _ actions: BrowserSignInActions) -> some View {
        switch status {
        case .idle:
            SVSmallButton(title: AppCopy.signIn, action: actions.begin)
        case .waitingForBrowser:
            SVBusyIndicator()
            SVSmallButton(title: AppCopy.signInReopen, action: actions.reopen)
            SVSmallButton(title: CreatorCopy.cancel, action: actions.cancel)
        case .browserUnavailable:
            SVSmallButton(title: AppCopy.signInCopyLink, action: actions.copyLink)
            // Consistent with the same state as the avatar menu: closing is equivalent to abandoning this attempt.
            SVSmallButton(title: CreatorCopy.close, action: actions.cancel)
        case .failed:
            SVSmallButton(title: AppCopy.signInRetry, action: actions.begin)
        }
    }

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            SVSettingsGroupLabel(CreatorCopy.profile)
            SVSettingsCard {
                SVSettingsRow(title: CreatorCopy.name) {
                    Text(appServices.credentials.displayName ?? CreatorCopy.notRetrieved).foregroundStyle(Theme.Colors.textMuted)
                }
                SVSettingsRow(title: CreatorCopy.account, showsDivider: false) {
                    Text(appServices.credentials.accountEmail ?? CreatorCopy.notRetrieved).foregroundStyle(Theme.Colors.textMuted)
                        .textSelection(.enabled)
                }
            }
            SVSettingsGroupLabel(AppCopy.accountManagement)
            SVSettingsCard {
                SVSettingsRow(title: AppCopy.signOut, showsDivider: false) {
                    SVSmallButton(title: AppCopy.signOutEllipsis) { router.present(.signOut) }
                }
            }
        }
    }
}
