import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

final class DragHandleView: NSView {
    var clampsToVisibleScreen: Bool
    var onDoubleClick: (() -> Void)?
    var onDragEnded: (NSPoint) -> Void
    private var initialWindowOrigin: NSPoint?
    private var initialMouseLocation: NSPoint?

    init(
        clampsToVisibleScreen: Bool,
        onDoubleClick: (() -> Void)?,
        onDragEnded: @escaping (NSPoint) -> Void
    ) {
        self.clampsToVisibleScreen = clampsToVisibleScreen
        self.onDoubleClick = onDoubleClick
        self.onDragEnded = onDragEnded
        super.init(frame: .zero)
        // Hit-test only — never paint. An opaque default NSView shows as a gray
        // slab on top of SwiftUI capsules / FloatingCardShell drag chrome.
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Intentionally empty: SwiftUI owns all chrome.
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            initialWindowOrigin = nil
            initialMouseLocation = nil
            onDoubleClick?()
            return
        }
        guard let window else { return }
        initialWindowOrigin = window.frame.origin
        initialMouseLocation = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window,
              let initialWindowOrigin,
              let initialMouseLocation
        else { return }

        let currentMouseLocation = NSEvent.mouseLocation
        let origin = NSPoint(
            x: initialWindowOrigin.x + currentMouseLocation.x - initialMouseLocation.x,
            y: initialWindowOrigin.y + currentMouseLocation.y - initialMouseLocation.y
        )
        if clampsToVisibleScreen {
            let screen = NSScreen.screens.first {
                $0.frame.contains(currentMouseLocation)
            } ?? FloatingPanelPlacementState.targetScreen(for: window)
            window.setFrameOrigin(
                FloatingPanelPlacementState.clampOrigin(
                    origin,
                    for: window.frame.size,
                    in: screen.visibleFrame
                )
            )
        } else {
            window.setFrameOrigin(origin)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            initialWindowOrigin = nil
            initialMouseLocation = nil
        }
        guard initialWindowOrigin != nil, let window else { return }
        onDragEnded(window.frame.origin)
    }
}
