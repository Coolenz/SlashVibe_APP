import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

final class SVModalEscapeAnchorView: NSView {
    var onEscape: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            SVModalEscapeRouter.shared.unregister(self)
        } else {
            SVModalEscapeRouter.shared.register(self)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
