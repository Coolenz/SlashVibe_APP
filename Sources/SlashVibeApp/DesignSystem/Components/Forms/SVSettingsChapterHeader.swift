import SwiftUI

/// Settings page section title (`.st-ch`): title 24 + a one-line subtitle.
struct SVSettingsChapterHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title).font(Typography.chapterTitle()).foregroundStyle(Theme.Colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(Typography.body()).foregroundStyle(Theme.Colors.textMuted)
        }
        // No inset: the section title and the main page title are at the same left edge of `PageContainer`.
        .padding(.bottom, Theme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
