import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

struct MenuBarSessionLabel: View {
    /// Error held while the main window is not visible: if present, a red dot lights at the icon's top right; it pops up and goes out when the main window opens.
    @ObservedObject var notices: NoticeCenter

    // MenuBarExtra extracts the NSImage; bake the clip (and the dot) into it instead of
    // relying on SwiftUI view modifiers that the status item does not preserve.
    private static let roundedIcon = makeIcon(withDot: false)
    private static let roundedIconWithDot = makeIcon(withDot: true)

    private static func makeIcon(withDot: Bool) -> NSImage {
        guard let source = NSImage(named: "SlashVibeMenuBarIcon") else {
            preconditionFailure("Missing SlashVibeMenuBarIcon asset")
        }
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
            source.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            if withDot {
                let dot = NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)
                NSColor(Theme.Colors.error).setFill()
                NSBezierPath(ovalIn: dot).fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    var body: some View {
        Image(nsImage: notices.snapshot.hasDeferred ? Self.roundedIconWithDot : Self.roundedIcon)
            .renderingMode(.original)
            .accessibilityLabel("SlashVibe")
            .background(MenuBarHoverHighlight())
    }
}

/// MenuBarExtra extracts the label image, so hover feedback belongs to its native button.
private struct MenuBarHoverHighlight: NSViewRepresentable {
    func makeNSView(context: Context) -> HoverObserver { HoverObserver() }
    func updateNSView(_ nsView: HoverObserver, context: Context) { nsView.attach() }

    final class HoverObserver: NSView {
        private weak var statusButton: NSStatusBarButton?
        private var hoverArea: NSTrackingArea?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            attach()
        }

        func attach() {
            guard statusButton == nil, let root = window?.contentView,
                  let button = findButton(in: root) else { return }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            button.addTrackingArea(area)
            statusButton = button
            hoverArea = area
        }

        private func findButton(in view: NSView) -> NSStatusBarButton? {
            if let button = view as? NSStatusBarButton { return button }
            for child in view.subviews {
                if let button = findButton(in: child) { return button }
            }
            return nil
        }

        private func detach() {
            if let hoverArea { statusButton?.removeTrackingArea(hoverArea) }
            hoverArea = nil
            statusButton = nil
        }

        override func mouseEntered(with event: NSEvent) { statusButton?.highlight(true) }
        override func mouseExited(with event: NSEvent) { statusButton?.highlight(false) }

        static func dismantle(_ view: HoverObserver) { view.detach() }
    }

    static func dismantleNSView(_ nsView: HoverObserver, coordinator: ()) {
        HoverObserver.dismantle(nsView)
    }
}
