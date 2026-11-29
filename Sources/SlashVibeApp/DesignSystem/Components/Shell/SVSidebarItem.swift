import SwiftUI

/// Shared geometry and selection for the main and Settings sidebars.
struct SVSidebarItem: View {
    @State private var isHovered = false
    let title: String
    let icon: String
    let isSelected: Bool
    var badge: String? = nil
    var badgeTint: Color = Theme.Colors.accentGreen
    var muted = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.md) {
                SVIcon(asset: icon, size: Theme.Layout.night(20))
                Text(title).font(Typography.sectionTitle(.regular))
                    .tracking(Theme.Layout.night(0.32))
                    .lineLimit(1)
                Spacer(minLength: Theme.Layout.night(4))
                if let badge {
                    Text(badge).font(Typography.caption())
                        .monospacedDigit()
                        .foregroundStyle(badgeTint)
                }
            }
            .foregroundStyle(isSelected ? Theme.Colors.navSelectedText
                : (muted ? Theme.Colors.textMuted : Theme.Colors.inkSecondaryStrong))
            .padding(.horizontal, Theme.Spacing.xs).frame(height: Theme.Layout.night(30))
            .background(isSelected ? Theme.Colors.navSelectedPillFill : (isHovered ? Theme.Colors.hoverFill : .clear),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            .animation(.easeOut(duration: 0.12), value: isSelected)
            // The hit area covers the whole card: a plain Button by default responds only to the icon and text glyphs,
            // and without a contentShape the padding and trailing space cannot be clicked.
            .contentShape(Rectangle())
        }
        .buttonStyle(.svPress)
        .onHover { isHovered = $0 }
        // When another item is clicked, or the whole page is swapped out under the pointer, the system does not always send an "exit",
        // and the hover background stays on the old item. Clear hover as soon as the selection state changes; the next pointer move reports it again.
        .onChange(of: isSelected) { _ in isHovered = false }
        .onDisappear { isHovered = false }
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
