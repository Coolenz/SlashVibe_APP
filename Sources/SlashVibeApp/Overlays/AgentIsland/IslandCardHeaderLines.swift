import SlashVibeDomain
import SwiftUI

/// Session card header (modeled on the plugin row of the plugin management page):
/// - Title row: title (`body` medium) + unread dot; on the right, the Working duration + `trailing` (jump, expand arrow).
/// - Status row: status dot + status · provider · project path, followed by the approval tier label and the account quota.
///
/// The schedule of `TimelineView` starts from the duration anchor and does not use `.now`.
struct IslandCardHeaderLines<Trailing: View>: View {
    /// Provider name ("Codex" / "Claude"), always shown in the status row.
    let providerLabel: String
    /// Folded project path (`~/…/project`); when nil the status row has only the provider.
    let directory: String?
    /// Display title (always non-empty; see `IslandCard.displayTitle` for the fallback chain).
    let displayTitle: String
    /// Start of this Working turn; nil = no duration shown.
    let workStartedAt: Date?
    /// Account subscription quota (5H/7D balance + reset countdown); nil = not shown (silent contract).
    var accountQuota: IslandAccountQuota? = nil
    /// Approval tier label text ("AUTO" / "AUTO·ASK"); nil = default expectation, not shown.
    var approvalBadgeText: String? = nil
    /// Unread dot (synthesized result of turn completion establishing × viewing clearing); false = not shown.
    var hasUnread: Bool = false
    let status: PresenceStatus
    /// Right side of the title row: jump + expand arrow (the duration is already inserted before it by this view).
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            HStack(alignment: .center, spacing: Theme.Spacing.sm) {
                Text(displayTitle)
                    .font(Typography.body(.medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if hasUnread {
                    // Unread dot: the same-position metaphor as the agent GUI's yellow dot, attached after the title.
                    IslandStatusDot(color: Theme.Colors.logoAccent)
                }
                Spacer(minLength: 0)
                HStack(spacing: Theme.Spacing.xs) {
                    if let workStartedAt {
                        IslandWorkingDurationChip(startedAt: workStartedAt)
                            .equatable()
                    }
                    trailing()
                }
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)
            }

            statusLine
        }
    }

    private var statusLine: some View {
        HStack(spacing: Theme.Spacing.sm) {
            IslandStatusDot(color: status.islandStatusColor)
            Text(metaText)
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if let approvalBadgeText {
                Text(approvalBadgeText)
                    .font(Typography.caption(.medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .padding(.horizontal, Theme.Spacing.xs)
                    .padding(.vertical, nightScaled(1))
                    .background(
                        Theme.Colors.nightControl,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                    )
                    .fixedSize()
            }
            if let accountQuota {
                IslandAccountQuotaChip(quota: accountQuota)
                    .fixedSize()
            }
        }
    }

    /// Status · provider · project path: one run of text truncated in the middle as a whole.
    private var metaText: String {
        [status.islandBadgeTitle, providerLabel, directory]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// Account quota: the 5H/7D balance at the end of the status row + the 5h window reset countdown.
/// The countdown refreshes every 60s with `TimelineView` (same policy as the Working duration; the quota data itself
/// updates at the 5-minute level, and countdown drift does not exceed one refresh period).
private struct IslandAccountQuotaChip: View {
    let quota: IslandAccountQuota

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Text(IslandAccountQuotaFormatting.label(for: quota, now: context.date))
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

/// Working duration: an independent Equatable, to avoid the parent's unrelated refreshes rebuilding `TimelineView`.
private struct IslandWorkingDurationChip: View, Equatable {
    let startedAt: Date

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 60)) { context in
            Text(IslandWorkDurationFormatting.string(from: startedAt, to: context.date))
                .font(Typography.caption())
                .foregroundStyle(Theme.Colors.textMuted)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: true)
        }
    }
}
