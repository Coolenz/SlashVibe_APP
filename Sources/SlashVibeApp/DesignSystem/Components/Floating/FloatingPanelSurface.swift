import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

extension View {
    /// Applies unified floating-panel chrome: rounded fill, border, and CALayer shadow
    /// matched to the corner radius (avoids SwiftUI rectangular shadow corner artifacts).
    func floatingPanelSurface(
        width: CGFloat? = nil,
        fillsAvailableHeight: Bool = false
    ) -> some View {
        let radius = FloatingPanelTokens.cornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        return frame(width: width)
            .background {
                FloatingPanelShadowLayer(cornerRadius: radius)
            }
            .background(Theme.Colors.window, in: shape)
            .overlay {
                shape.strokeBorder(
                    FloatingPanelTokens.borderColor,
                    lineWidth: FloatingPanelTokens.borderWidth
                )
            }
            .fixedSize(horizontal: false, vertical: !fillsAvailableHeight)
    }
}

private struct FloatingPanelShadowLayer: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> FloatingPanelShadowView {
        FloatingPanelShadowView(cornerRadius: cornerRadius)
    }

    func updateNSView(_ nsView: FloatingPanelShadowView, context: Context) {
        nsView.cornerRadius = cornerRadius
        nsView.needsLayout = true
    }
}

private final class FloatingPanelShadowView: NSView {
    var cornerRadius: CGFloat

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        wantsLayer = true
        appearance = NSAppearance(named: .darkAqua)
        applyShadowStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    private func applyShadowStyle() {
        guard let layer else { return }
        // Match Theme.Colors.window (#111111) — never NSColor.white (bleeds in light system appearance).
        layer.backgroundColor = NSColor(srgbRed: 17 / 255, green: 17 / 255, blue: 17 / 255, alpha: 1).cgColor
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = FloatingPanelTokens.cardShadowOpacity
        layer.shadowRadius = FloatingPanelTokens.cardShadowRadius
        layer.shadowOffset = CGSize(width: 0, height: -FloatingPanelTokens.cardShadowY)
    }

    override func layout() {
        super.layout()
        guard let layer else { return }
        layer.cornerRadius = cornerRadius
        layer.shadowPath = CGPath(
            roundedRect: bounds,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
    }
}
