import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

@MainActor
enum FloatingPanelAnimator {
    /// Entrance only fades in and does not change the window frame: the frame belongs to the panel's own size owner. A window frame animation writes back
    /// the frame recorded at its start at the moment it finishes; if the animation is suspended (e.g. screen lock) and completes later, a window size
    /// that has since changed gets overwritten with the old value.
    static func present(_ panel: NSPanel) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }
}
