import SwiftUI

/// Unified interaction state for clickable elements that draw their own appearance (text links, icons, list rows, cards, capsules).
/// Standard text buttons use `SVButton`; use this only where the appearance is not a standard button, in place of `.buttonStyle(.plain)`,
/// so hover, pressed, and disabled feedback is consistent across the window (the "Frontend Logic and Delivery Notes" section 6: background transition 100ms linear).
struct SVInteractiveStyle: ButtonStyle {
    enum Kind: Equatable {
        /// Only text or an icon, no background: on hover it moves toward the body color, and on press it fades.
        case text
        /// A shaped block (row, card, capsule, small button with a background): hover overlays a hover background color, and press goes one level darker.
        /// `outset` makes the background extend one ring beyond the content (for list rows whose content touches the edge).
        case surface(cornerRadius: CGFloat, outset: CGFloat)
        /// The component already handles hover itself (sidebar item, page number, etc.): only press and disabled are added here.
        case pressOnly
    }

    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        SVInteractiveBody(kind: kind, configuration: configuration)
    }
}

private struct SVInteractiveBody: View {
    let kind: SVInteractiveStyle.Kind
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        let pressed = configuration.isPressed
        Group {
            switch kind {
            case .text:
                configuration.label
                    // Brighten at night, darken by day; both move toward the body color.
                    .brightness(hovered && isEnabled ? (colorScheme == .dark ? 0.22 : -0.22) : 0)
                    .opacity(pressed ? 0.6 : 1)
            case .surface(let cornerRadius, let outset):
                configuration.label
                    // Overlaid above the content: visible even when the content has its own solid background (neon-green button, control background).
                    .overlay {
                        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        ZStack {
                            shape.fill(Theme.Colors.hoverFill).opacity(isEnabled && (hovered || pressed) ? 1 : 0)
                            shape.fill(Theme.Colors.hoverFill).opacity(isEnabled && pressed ? 1 : 0)
                        }
                        .padding(-outset)
                        .allowsHitTesting(false)
                    }
                    .opacity(pressed ? 0.85 : 1)
            case .pressOnly:
                configuration.label.opacity(pressed ? 0.7 : 1)
            }
        }
        .opacity(isEnabled ? 1 : 0.45)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .animation(.linear(duration: 0.1), value: hovered)
        .animation(.linear(duration: 0.1), value: pressed)
    }
}

extension ButtonStyle where Self == SVInteractiveStyle {
    /// Text links, icon-only.
    static var svText: SVInteractiveStyle { SVInteractiveStyle(kind: .text) }
    /// Square icon button of about 28pt: on hover a corner-radius-6 background appears.
    static var svIcon: SVInteractiveStyle { SVInteractiveStyle(kind: .surface(cornerRadius: Theme.Radius.control, outset: 0)) }
    /// Rows, cards, capsules.
    static func svSurface(_ cornerRadius: CGFloat = 8, outset: CGFloat = 0) -> SVInteractiveStyle {
        SVInteractiveStyle(kind: .surface(cornerRadius: cornerRadius, outset: outset))
    }
    /// For when the component draws hover itself.
    static var svPress: SVInteractiveStyle { SVInteractiveStyle(kind: .pressOnly) }
}
