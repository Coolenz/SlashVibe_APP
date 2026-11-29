import AppKit
import SwiftUI

/// The menu panel itself (`.db-pop`).
struct SVMenuPanel: View {
    let sections: [SVMenuSection]
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: nightScaled(0)) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                if index > 0 {
                    Rectangle().fill(Theme.Colors.popoverLine).frame(height: 1)
                        .padding(.horizontal, Theme.Spacing.xs).padding(.vertical, Theme.Spacing.xs)
                        .accessibilityHidden(true)
                }
                if let title = section.title {
                    Text(title).font(Typography.caption()).foregroundStyle(Theme.Colors.textMuted)
                        .padding(.horizontal, nightScaled(10)).padding(.top, nightScaled(6)).padding(.bottom, nightScaled(2))
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(section.items) { item in
                    SVMenuRow(item: item) {
                        close()
                        item.action()
                    }
                }
            }
        }
        .padding(nightScaled(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .floatingSurface(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }
}
