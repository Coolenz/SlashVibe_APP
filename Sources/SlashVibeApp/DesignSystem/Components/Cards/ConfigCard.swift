import SwiftUI

struct ConfigCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        // Same appearance as the settings page card (`SVSettingsCard`): device sections do not look like a second set when placed with other sections.
        .padding(.horizontal, Theme.Spacing.xxl).padding(.vertical, Theme.Spacing.xs)
        .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.Colors.cardBorder, lineWidth: 1))
    }
}
