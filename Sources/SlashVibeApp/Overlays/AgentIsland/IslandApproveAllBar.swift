import SlashVibeDomain
import SwiftUI

/// The "Approve All" row when the same session has ≥ 2 write-back-capable approvals: explanatory text + primary button, with the background color the same as the home page entry block (`nightControl`).
struct IslandApproveAllBar: View {
    let count: Int
    let onApproveAll: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            IslandStatusDot(color: PresenceStatus.needsApproval.islandStatusColor)
            Text(AppCopy.islandApprovalsNeedYou(count))
                .font(Typography.control())
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
            Spacer(minLength: Theme.Spacing.sm)
            SVButton(title: AppCopy.islandApproveAll, size: .compact, variant: .primary, action: onApproveAll)
                .focusable(false)
        }
        .padding(.leading, Theme.Spacing.md)
        .padding(.trailing, Theme.Spacing.xs)
        .padding(.vertical, Theme.Spacing.xs)
        .background(Theme.Colors.nightControl, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
    }
}
