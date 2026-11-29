import SwiftUI

/// Settings page card (`.st-card`): corner radius 12, 24 left and right; thin dividers between rows, none after the last row.
struct SVSettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: nightScaled(0)) { content }
            .padding(.horizontal, Theme.Spacing.xxl).padding(.vertical, Theme.Spacing.xs)
            .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Colors.cardBorder, lineWidth: 1))
    }
}
