import SwiftUI

/// Update notice bubble at the bottom-left of the sidebar: appears automatically when a new version is detected and stays
/// until the user acts (Update Now / Remind Me Later / Close); it has no anchor tail; it fades in and floats up from below on show and dismiss.
struct UpdateNoticeBubble: View {

    let title: String
    var versionText: String = ""
    var noteText: String = ""
    let onUpdateNow: () -> Void
    let onRemindLater: () -> Void

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                SVIcon(asset: "NightDownload", size: n(20))
                    .foregroundStyle(Theme.Colors.accentDeep)
                Text(title)
                    .font(Typography.sectionTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer(minLength: n(2))
                SVIconButton.close(label: CreatorCopy.updateNoticeClose, frame: 20, hitSide: 32, action: onRemindLater)
            }
            if !versionText.isEmpty {
                Text(versionText)
                    .font(Typography.caption(.medium))
                    .foregroundStyle(Theme.Colors.accentDeep)
                    .padding(.horizontal, Theme.Spacing.sm).padding(.vertical, Theme.Spacing.xxs)
                    .background(Theme.Colors.accentSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            }
            if !noteText.isEmpty {
                // The bubble carries only a summary (capped at 3 lines); the full update highlights are in the "What's New" section of the update dialog.
                Text(noteText)
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The card width is fixed per the design spec, and the English action labels (Remind Me Later / Update Now)
            // do not fit side by side; when they do not fit horizontally, fall back to a full-width vertical stack to avoid truncation and wrapping.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Spacing.sm) {
                    Spacer(minLength: 0)
                    SVPageButton(title: CreatorCopy.updateNoticeRemindLater, action: onRemindLater)
                    SVPageButton(title: CreatorCopy.updateNoticeUpdateNow, primary: true, action: onUpdateNow)
                }
                VStack(spacing: Theme.Spacing.sm) {
                    SVPageButton(title: CreatorCopy.updateNoticeRemindLater, fillsWidth: true, action: onRemindLater)
                    SVPageButton(title: CreatorCopy.updateNoticeUpdateNow, primary: true, fillsWidth: true, action: onUpdateNow)
                }
            }
            .environment(\.svButtonInDialog, true)
        }
        .padding(Theme.Spacing.md)
        .frame(width: n(210), alignment: .leading)
        .floatingSurface(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
