import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

struct SVModalEscapeAnchor: NSViewRepresentable {
    let onEscape: (() -> Void)?

    func makeNSView(context: Context) -> SVModalEscapeAnchorView {
        let view = SVModalEscapeAnchorView()
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ view: SVModalEscapeAnchorView, context: Context) {
        view.onEscape = onEscape
    }

    static func dismantleNSView(_ view: SVModalEscapeAnchorView, coordinator: ()) {
        SVModalEscapeRouter.shared.unregister(view)
    }
}
