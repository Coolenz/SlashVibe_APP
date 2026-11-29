import SwiftUI

/// Shared metadata and title baselines for every main-window page and the settings sheet.
struct SVPageHeader<Metadata: View, Trailing: View>: View {
    let title: String
    @ViewBuilder var metadata: Metadata
    @ViewBuilder var trailing: Trailing

    private func n(_ value: CGFloat) -> CGFloat { Theme.Layout.night(value) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            metadata
                .font(Typography.sectionTitle(.regular))
                .frame(height: Theme.Layout.pageMetaHeight)
                .foregroundStyle(Theme.Colors.textMuted)
            HStack {
                Text(title)
                    .font(Typography.pageTitle())
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer(minLength: n(12))
                trailing
            }.frame(height: n(40))
        }
        .frame(height: Theme.Layout.mainPageHeaderHeight, alignment: .topLeading)
    }
}

extension SVPageHeader where Metadata == AnyView, Trailing == AnyView {
    /// Metadata on the left and a description on the right, each one run of text; the right description may be omitted.
    init(title: String, metadata: String, trailing: String = "") {
        self.init(title: title) {
            AnyView(HStack {
                Text(metadata)
                Spacer()
                Text(trailing)
            })
        } trailing: {
            AnyView(EmptyView())
        }
    }
}
