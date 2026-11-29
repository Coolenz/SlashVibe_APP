import SlashVibeDomain
import SwiftUI

/// Tools area of the expanded detail:
/// each row is one tool; when a row is waiting for a user decision (`pendingApproval != nil`) it shows a yellow dot +
/// inline approve / deny (writeBack) or the "Handle in the agent host" hint (sourceOnly),
/// and the command is written only once; a purely running row has a blue dot and no inline action.
struct IslandToolsSection: View {
    let tools: [IslandToolRow]
    let onApprove: (ApprovalRequest) -> Void
    let onDeny: (ApprovalRequest) -> Void
    /// Secondary "Allow for this conversation" tier (appears only when an MCP approval declares a session tier; always is not
    /// provided in the island). The main actions are still allow once + deny.
    let onApproveForSession: (ApprovalRequest) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            IslandSectionLabel(title: AppCopy.islandToolsActive(tools.count))

            ForEach(tools) { tool in
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                        IslandStatusDot(
                            color: tool.pendingApproval == nil
                                ? PresenceStatus.working.islandStatusColor
                                : PresenceStatus.needsApproval.islandStatusColor
                        )
                        Text(tool.name)
                            .font(Typography.mono(.medium))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                            .fixedSize()
                        if let summary = tool.summary {
                            Text(summary)
                                .font(Typography.mono())
                                .foregroundStyle(Theme.Colors.textMuted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                    }

                    if let item = tool.pendingApproval {
                        approvalActions(item)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func approvalActions(_ item: IslandApprovalItem) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Spacer(minLength: 0)
            if item.canWriteBack {
                SVButton(title: AppCopy.islandDeny, size: .compact, variant: .danger) {
                    onDeny(item.request)
                }
                if item.request.availablePersistence.contains(.session) {
                    SVButton(title: AppCopy.islandApproveSession, size: .compact, variant: .secondary) {
                        onApproveForSession(item.request)
                    }
                }
                SVButton(title: AppCopy.islandApprove, size: .compact, variant: .primary) {
                    onApprove(item.request)
                }
            } else {
                Text(AppCopy.islandHandleInHost)
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .lineLimit(1)
            }
        }
        .focusable(false)
    }
}

/// Section title inside a card (same as the home page "Recent input" and menu group titles: 12pt gray text).
struct IslandSectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(Typography.caption())
            .foregroundStyle(Theme.Colors.textMuted)
            .accessibilityAddTraits(.isHeader)
    }
}
