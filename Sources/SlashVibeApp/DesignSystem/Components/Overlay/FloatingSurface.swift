import SwiftUI

extension View {
    /// Floating-layer base (dialogs, menus, status panels, dropdowns, notice bubbles, playback bar): background color + 1px stroke + design spec `--shadow`.
    /// The shadow is drawn only on the base shape. SwiftUI's `.shadow` applied to a group of content casts a ring of shadow for each subview inside,
    /// so on a day-mode white background buttons and segmented controls would all "float up".
    /// `castsShadow == false`: for a floating `NSPanel` (Agent Island) whose window is the same size as the base, the shadow falls outside the window and cannot be drawn,
    /// and during the open/close transition it would show half-cut in the larger canvas, so these panels draw no shadow.
    func floatingSurface<S: InsettableShape>(_ shape: S, fill: Color = Theme.Colors.popover,
                                             border: Color = Theme.Colors.popoverBorder,
                                             castsShadow: Bool = true) -> some View {
        background {
            shape.fill(fill)
                .shadow(color: castsShadow ? Theme.Colors.shadow : .clear, radius: nightScaled(20), y: nightScaled(16))
        }
        .overlay(shape.strokeBorder(border, lineWidth: 1))
    }
}
