import SwiftUI

struct SectionLabel: View {
    let title: String
    var topSpacing: Bool = true
    var topSpacingAmount: CGFloat = 12
    var bottomSpacing: CGFloat = 12

    var body: some View {
        // Same appearance as the settings page group title (`SVSettingsGroupLabel`): gray 14, indent 24, not uppercased.
        Text(title)
            .font(Typography.body())
            .foregroundStyle(Theme.Colors.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.xxl)
            .padding(.top, topSpacing ? nightScaled(18) : 0)
            .padding(.bottom, Theme.Spacing.md)
    }
}

struct BreakpointGrid<Content: View>: View {
    @Environment(\.slashVibeBreakpoint) private var breakpoint

    let compactColumns: Int
    let regularColumns: Int
    let wideColumns: Int
    var spacing: CGFloat = Theme.Layout.gridGap
    @ViewBuilder let content: Content

    var body: some View {
        let columns = columnCount(for: breakpoint)
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns),
            spacing: spacing
        ) {
            content
        }
    }

    private func columnCount(for breakpoint: SlashVibeBreakpoint) -> Int {
        switch breakpoint {
        case .compact: return compactColumns
        case .regular: return regularColumns
        case .wide: return wideColumns
        }
    }
}
