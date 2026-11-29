import SlashVibeDeviceProtocols
import SwiftUI

struct SVPageNumber: View {
    let number: Int
    let isSelected: Bool
    let accessibilityLabel: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(String(number))
                .font(Typography.control(.medium).monospacedDigit())
                .frame(width: 32, height: 32)
                .foregroundStyle(isSelected ? Theme.Colors.mainBackground : Theme.Colors.textPrimary)
                .background(isSelected ? Theme.Colors.logoAccent : (isHovered ? Theme.Colors.nightControl : .clear),
                            in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.svPress)
        // Design spec V2States "Focus" column: the page number has a keyboard focus ring.
        .svFocusRing(cornerRadius: Theme.Radius.control)
        .onHover { isHovered = $0 }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
