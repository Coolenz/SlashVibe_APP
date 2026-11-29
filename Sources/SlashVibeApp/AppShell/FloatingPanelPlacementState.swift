import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

@MainActor
final class FloatingPanelPlacementState {
    private let anchor: FloatingPanelAnchor
    private(set) var userPlacedOrigin: NSPoint?

    init(anchor: FloatingPanelAnchor) {
        self.anchor = anchor
    }

    func place(_ panel: NSPanel) {
        let screen = Self.targetScreen(for: panel)
        let origin = userPlacedOrigin.map { Self.clamped($0, for: panel.frame.size, in: screen.visibleFrame) }
            ?? defaultOrigin(for: panel.frame.size, in: screen.visibleFrame)
        panel.setFrameOrigin(origin)
    }

    func adjustForSizeChange(_ panel: NSPanel, previousSize: NSSize) {
        let screen = Self.targetScreen(for: panel)
        let currentOrigin = panel.frame.origin
        let origin: NSPoint

        if userPlacedOrigin != nil {
            origin = Self.clamped(currentOrigin, for: panel.frame.size, in: screen.visibleFrame)
            userPlacedOrigin = origin
        } else {
            // Pin the top edge and keep the anchor's horizontal centering, so
            // width morphs (idle capsule ↔ stack) grow symmetrically per frame.
            let oldTop = currentOrigin.y + previousSize.height
            let anchorX = defaultOrigin(for: panel.frame.size, in: screen.visibleFrame).x
            origin = Self.clamped(
                NSPoint(x: anchorX, y: oldTop - panel.frame.height),
                for: panel.frame.size,
                in: screen.visibleFrame
            )
        }

        panel.setFrameOrigin(origin)
    }

    func recordUserPlacedOrigin(_ origin: NSPoint) {
        userPlacedOrigin = origin
    }

    func resetUserPlacement() {
        userPlacedOrigin = nil
    }

    private func defaultOrigin(for size: NSSize, in visibleFrame: NSRect) -> NSPoint {
        let x: CGFloat
        let y: CGFloat
        switch anchor {
        case .topCenter(let offset):
            x = visibleFrame.midX - size.width / 2
            y = visibleFrame.maxY - size.height - offset
        case .upperCenter(let verticalFraction):
            x = visibleFrame.midX - size.width / 2
            let centerY = visibleFrame.maxY - visibleFrame.height * verticalFraction
            y = centerY - size.height / 2
        case .topRight(let horizontal, let top):
            x = visibleFrame.maxX - size.width - horizontal
            y = visibleFrame.maxY - size.height - top
        case .bottomRight(let margin):
            x = visibleFrame.maxX - size.width - margin
            y = visibleFrame.minY + margin
        }
        return Self.clamped(NSPoint(x: x, y: y), for: size, in: visibleFrame)
    }

    static func targetScreen(for window: NSWindow) -> NSScreen {
        let midpoint = NSPoint(x: window.frame.midX, y: window.frame.midY)
        return NSScreen.screens.first { $0.frame.contains(midpoint) }
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
            ?? NSScreen.screens[0]
    }

    /// Keep a panel origin inside a screen's visible frame (used while dragging too).
    static func clampOrigin(_ origin: NSPoint, for size: NSSize, in visibleFrame: NSRect) -> NSPoint {
        NSPoint(
            x: min(max(origin.x, visibleFrame.minX), max(visibleFrame.minX, visibleFrame.maxX - size.width)),
            y: min(max(origin.y, visibleFrame.minY), max(visibleFrame.minY, visibleFrame.maxY - size.height))
        )
    }

    private static func clamped(_ origin: NSPoint, for size: NSSize, in visibleFrame: NSRect) -> NSPoint {
        clampOrigin(origin, for: size, in: visibleFrame)
    }
}
