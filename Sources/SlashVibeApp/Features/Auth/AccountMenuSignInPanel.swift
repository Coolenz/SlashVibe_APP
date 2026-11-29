import SwiftUI

/// Sign-in process in the avatar menu: three looks — waiting, browser could not open, failed — occupying the area below the menu divider.
/// Each look is a title, a one-line description, and two equal-width buttons; the buttons are the same tier as those in the Settings rows.
struct AccountMenuSignInPanel: View {
    let status: BrowserSignInStatus
    let actions: BrowserSignInActions
    @State private var copiedLink = false

    /// How long "Copied" stays, consistent with the copy button in the technical details.
    static let copiedFeedbackDuration: Duration = .milliseconds(1500)

    var body: some View {
        if let copy = status.copy {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.sm) {
                        Text(copy.title).font(Typography.control(.medium))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if status == .waitingForBrowser { SVBusyIndicator() }
                    }
                    Text(copy.detail).font(Typography.caption())
                        .foregroundStyle(Theme.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Theme.Spacing.sm) { buttons }
            }
            .padding(.horizontal, Theme.Spacing.sm).padding(.top, Theme.Spacing.xs).padding(.bottom, Theme.Spacing.sm)
            // Same width as the menu header: long copy wraps within this width and does not widen the menu.
            .frame(width: AccountMenuPopover.headerContentWidth + 2 * Theme.Spacing.xs, alignment: .leading)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch status {
        case .idle:
            EmptyView()
        case .waitingForBrowser:
            SVButton(title: AppCopy.signInReopen, size: .row, fillsWidth: true, action: actions.reopen)
            SVButton(title: CreatorCopy.cancel, size: .row, fillsWidth: true, action: actions.cancel)
        case .browserUnavailable:
            SVButton(title: copiedLink ? L10n.Notices.copied : AppCopy.signInCopyLink, size: .row,
                     variant: .primary, fillsWidth: true, action: copyLink)
            // Sign-in is still waiting for the callback; closing is equivalent to abandoning this attempt.
            SVButton(title: CreatorCopy.close, size: .row, fillsWidth: true, action: actions.cancel)
        case .failed:
            SVButton(title: AppCopy.signInRetry, size: .row, variant: .primary, fillsWidth: true,
                     action: actions.begin)
            SVButton(title: CreatorCopy.close, size: .row, fillsWidth: true, action: actions.dismissFailure)
        }
    }

    private func copyLink() {
        actions.copyLink()
        copiedLink = true
        Task { @MainActor in
            try? await Task.sleep(for: Self.copiedFeedbackDuration)
            copiedLink = false
        }
    }
}
