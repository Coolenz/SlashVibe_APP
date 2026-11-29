import SwiftUI

/// Group title on the settings page (design spec `.st-gl`): gray 14, left indent aligned with the text inside cards, with a description or button allowed on the right.
struct SVSettingsGroupLabel<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text(title)
            Spacer(minLength: nightScaled(12))
            trailing
        }
        .font(Typography.body())
        .foregroundStyle(Theme.Colors.textMuted)
        .padding(.horizontal, Theme.Spacing.xxl)
        .padding(.top, Theme.Spacing.xs)
    }
}


extension SVSettingsGroupLabel where Trailing == EmptyView {
    init(_ title: String) { self.init(title: title) { EmptyView() } }
}
