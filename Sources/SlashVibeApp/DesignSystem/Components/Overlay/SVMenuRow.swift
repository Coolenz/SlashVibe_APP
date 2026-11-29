import AppKit
import SwiftUI

/// Menu row (one row of `.db-pop`): the single-choice / multiple-choice options of Agent Island questions also use it.
struct SVMenuRow: View {
    let item: SVMenuItem
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: nightScaled(10)) {
                if let icon = item.icon {
                    Group {
                        switch icon {
                        case .asset(let name): SVIcon(asset: name, size: nightScaled(16))
                        case .symbol(let name): Image(systemName: name).font(Typography.symbol(.caption))
                        case .view(let view): view
                        }
                    }
                    .foregroundStyle(item.isDestructive ? Theme.Colors.error : Theme.Colors.textMuted)
                    .frame(width: nightScaled(16))
                }
                Text(item.title).font(Typography.control()).lineLimit(1)
                Spacer(minLength: nightScaled(8))
                if item.isSelected {
                    // Neon green is not used by day: contrast on a white background is insufficient (`accent` is black by day).
                    Image(systemName: "checkmark").font(Typography.symbol(.micro, .semibold))
                        .foregroundStyle(Theme.Colors.accent)
                }
            }
            .foregroundStyle(!item.isEnabled ? Theme.Colors.ink4
                             : item.isDestructive ? Theme.Colors.error : Theme.Colors.textPrimary)
            .padding(.horizontal, nightScaled(10))
            .frame(minHeight: nightScaled(32))
            .background(hovered && item.isEnabled ? Theme.Colors.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .disabled(!item.isEnabled)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(item.isSelected ? .isSelected : [])
    }
}
