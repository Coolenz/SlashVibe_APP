import AppKit
import SwiftUI

/// Trigger control that expands the menu on one click. When `width` is nil it has the same width as the trigger control (dropdown), otherwise the given width is used ("More" menu).
struct SVMenuButton<Label: View>: View {
    let accessibilityLabel: String
    var width: CGFloat? = nil
    var minWidth: CGFloat = 160
    var edge: SVMenuHost.Edge = .leading
    let sections: () -> [SVMenuSection]
    @ViewBuilder var label: Label

    @Environment(\.svMenuHost) private var host
    @State private var frame: CGRect = .zero
    /// Expand in place when there is no window layer outside the canvas.
    @State private var inlineOpen = false

    var body: some View {
        Button(action: open) { label.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { frame = proxy.frame(in: .named("nightCanvas")) }
                    .onChange(of: proxy.frame(in: .named("nightCanvas"))) { frame = $0 }
            })
            .overlay(alignment: edge == .leading ? .topLeading : .topTrailing) {
                if inlineOpen {
                    SVMenuPanel(sections: sections()) { inlineOpen = false }
                        .frame(width: menuWidth)
                        .offset(y: frame.height + nightScaled(4))
                        .background(SVModalEscapeAnchor(onEscape: { inlineOpen = false }))
                        .zIndex(10)
                }
            }
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(.isButton)
    }

    private var menuWidth: CGFloat { width ?? max(frame.width, nightScaled(minWidth)) }

    private func open() {
        guard let host else {
            inlineOpen.toggle()
            return
        }
        if host.request != nil {
            host.dismiss()
            return
        }
        host.present(sections: sections(), anchor: frame, width: menuWidth, edge: edge, label: accessibilityLabel)
    }
}
