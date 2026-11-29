import SwiftUI

/// One menu item row in a floating layer.
struct SVPopoverMenuItem<Trailing: View>: View {
    let title: String
    let icon: String
    var isHighlighted = false
    var action: (() -> Void)? = nil
    @ViewBuilder var trailing: Trailing
    @State private var hovered = false

    var body: some View {
        let row = HStack(spacing: Theme.Spacing.md) {
            SVIcon(asset: icon, size: nightScaled(16)).foregroundStyle(Theme.Colors.textMuted)
            Text(title).font(Typography.control()).foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1).fixedSize()
            Spacer(minLength: nightScaled(8))
            trailing.fixedSize()
        }
        .padding(.horizontal, Theme.Spacing.sm).frame(minHeight: nightScaled(32))
        .background((hovered || isHighlighted) && action != nil ? Theme.Colors.hoverFill : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        if let action {
            Button(action: action) { row }.buttonStyle(.svPress)
        } else {
            row
        }
    }
}


extension SVPopoverMenuItem where Trailing == EmptyView {
    init(title: String, icon: String, isHighlighted: Bool = false, action: (() -> Void)? = nil) {
        self.init(title: title, icon: icon, isHighlighted: isHighlighted, action: action) { EmptyView() }
    }
}
