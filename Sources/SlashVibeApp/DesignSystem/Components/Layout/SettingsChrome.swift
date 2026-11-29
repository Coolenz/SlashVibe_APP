import SwiftUI

// MARK: - Layout tokens

enum SettingsChrome {
    static let cardCornerRadius = Theme.Radius.card
    static let rowVerticalPadding: CGFloat = 12
    static let gridSpacing = Theme.Layout.gridGap
    static let insetPanelCornerRadius = Theme.Radius.control
}

// MARK: - Divider

struct SettingsDivider: View {
    var verticalPadding: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(Theme.Colors.ruleSoft)
            .frame(height: 1)
            .padding(.vertical, verticalPadding)
    }
}

