import SlashVibeDeviceProtocols
import SwiftUI

/// Formal Night selection: gray segment fill or a green outline on a dark word chip.
struct SVSelectionButtonStyle: ButtonStyle {
    let isSelected: Bool
    var outlined = false
    var selectionFill: Color? = nil
    var unselectedOutline: Color? = nil
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                outlined ? ((isSelected ? selectionFill : nil) ?? Theme.Colors.nightControl) : (isSelected ? Theme.Colors.navSelectedPillFill : (isHovered ? Theme.Colors.controlTintHover : .clear)),
                in: RoundedRectangle(cornerRadius: Theme.Layout.night(outlined ? 8 : 6))
            )
            .overlay {
                if outlined, let outline = isSelected ? Theme.Colors.logoAccent : unselectedOutline {
                    RoundedRectangle(cornerRadius: Theme.Radius.control)
                        .strokeBorder(outline, lineWidth: 1)
                }
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onChange(of: isSelected) { _ in isHovered = false }
    }
}
