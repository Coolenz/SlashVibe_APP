import AppKit
import SwiftUI

extension View {
    /// Context menu, drawn at the window layer. Left clicks pass through to the control below as usual; only right clicks are intercepted.
    func svContextMenu(label: String, width: CGFloat = 200,
                         sections: @escaping () -> [SVMenuSection]) -> some View {
        modifier(SVContextMenuModifier(label: label, width: width, sections: sections))
    }
}


private struct SVContextMenuModifier: ViewModifier {
    let label: String
    let width: CGFloat
    let sections: () -> [SVMenuSection]
    @Environment(\.svMenuHost) private var host
    @State private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { frame = proxy.frame(in: .named("nightCanvas")) }
                    .onChange(of: proxy.frame(in: .named("nightCanvas"))) { frame = $0 }
            })
            .overlay(RightClickCatcher { point in
                guard let host else { return }
                let anchor = CGRect(x: frame.minX + point.x, y: frame.minY + point.y, width: 0, height: 0)
                host.present(sections: sections(), anchor: anchor, width: nightScaled(width), edge: .leading, label: label)
            })
    }
}


/// Takes only right clicks: left click, hover, and scroll all pass through to the SwiftUI view below. The callback gives the point's position within this view (top-left origin).
private struct RightClickCatcher: NSViewRepresentable {
    let onRightClick: (CGPoint) -> Void

    func makeNSView(context: Context) -> RightClickView {
        let view = RightClickView()
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ view: RightClickView, context: Context) {
        view.onRightClick = onRightClick
    }

    final class RightClickView: NSView {
        var onRightClick: ((CGPoint) -> Void)?

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let isRight = event.type == .rightMouseDown || event.type == .rightMouseUp
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return isRight ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) {
            onRightClick?(convert(event.locationInWindow, from: nil))
        }

        override func mouseDown(with event: NSEvent) {
            // Only ⌃-click gets here (a left click let through by hitTest).
            onRightClick?(convert(event.locationInWindow, from: nil))
        }
    }
}
