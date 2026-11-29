import SwiftUI

/// Subagents area of the expanded detail: each row has a purple dot + name + progress on the right (same as the home page "Apps" column: thin dividers between rows).
struct IslandSubagentsSection: View {
    let subagents: [IslandSubagentRow]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            IslandSectionLabel(title: AppCopy.islandSubagentsWorking(subagents.count))

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                ForEach(subagents) { row in
                    HStack(spacing: Theme.Spacing.sm) {
                        IslandStatusDot(color: Theme.Colors.planLite)
                        Text(row.label)
                            .font(Typography.control())
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: Theme.Spacing.xs)
                        Text(row.detail)
                            .font(Typography.caption())
                            .foregroundStyle(Theme.Colors.textMuted)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
    }
}
