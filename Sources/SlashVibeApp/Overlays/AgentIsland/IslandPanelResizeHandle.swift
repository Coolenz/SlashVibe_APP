import SlashVibeDeviceProtocols
import AppKit
import SwiftUI

/// Island-only panel resize grip (bottom-right of the expanded surface).
///
/// Borderless panels have no title-bar resize edges, so the grip resizes the
/// panel directly (pinning the top-left corner) and reports the resulting size
/// so the Island content stays in sync on the same frame.
///
/// Drag policy (direct display): on each event the panel frame `setFrame`s 1:1 following the hand, and content reflows instantly to the reported size
/// (`onResize` → `model.setCustomPeekSize`, memory only); on release the final size is submitted and persisted once
/// (`commitCustomPeekSize`).
struct IslandPanelResizeHandle: NSViewRepresentable {
    var onResizeStateChange: ((Bool) -> Void)?
    var onResize: (CGSize) -> Void

    func makeNSView(context: Context) -> IslandResizeHandleView {
        IslandResizeHandleView(
            onResizeStateChange: onResizeStateChange,
            onResize: onResize
        )
    }

    func updateNSView(_ nsView: IslandResizeHandleView, context: Context) {
        nsView.onResizeStateChange = onResizeStateChange
        nsView.onResize = onResize
    }

    static func dismantleNSView(_ nsView: IslandResizeHandleView, coordinator: ()) {
        nsView.endResize()
    }
}

final class IslandResizeHandleView: NSView {
    var onResizeStateChange: ((Bool) -> Void)?
    var onResize: (CGSize) -> Void

    private var initialWindowFrame: NSRect?
    private var initialMouseLocation: NSPoint?
    private var isResizing = false
    /// The most recent drag size (the final size is submitted on release).
    private var lastDragSize: CGSize?

    private enum Limits {
        static let minWidth: CGFloat = 260
        static let minHeight: CGFloat = 220
    }

    init(
        onResizeStateChange: ((Bool) -> Void)?,
        onResize: @escaping (CGSize) -> Void
    ) {
        self.onResizeStateChange = onResizeStateChange
        self.onResize = onResize
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {}

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        initialWindowFrame = window.frame
        initialMouseLocation = NSEvent.mouseLocation
        isResizing = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window,
              let initialWindowFrame,
              let initialMouseLocation
        else { return }

        let current = NSEvent.mouseLocation
        let dx = current.x - initialMouseLocation.x
        // Window coordinates grow upward; dragging the bottom-right grip down
        // (decreasing y) must grow the panel taller.
        let dy = initialMouseLocation.y - current.y

        if !isResizing {
            let distance = hypot(dx, dy)
            guard distance >= 2 else { return }
            isResizing = true
            onResizeStateChange?(true)
        }

        let size = clampedSize(
            CGSize(
                width: initialWindowFrame.width + dx,
                height: initialWindowFrame.height + dy
            ),
            window: window
        )

        lastDragSize = size
        // The panel frame follows the hand 1:1 on each event; content reflows instantly to the new size (onResize → setCustomPeekSize).
        window.setFrame(
            NSRect(origin: initialWindowFrame.origin, size: size),
            display: true
        )
        onResize(size)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            initialWindowFrame = nil
            initialMouseLocation = nil
            lastDragSize = nil
        }
        guard isResizing else { return }
        isResizing = false
        // Submit the final size (the last mouseDragged has already passed it; this ensures that after the clamp it wraps up
        // in the same runloop turn as onResizeStateChange).
        if let lastDragSize {
            onResize(lastDragSize)
        }
        onResizeStateChange?(false)
    }

    /// After the handle is removed from the view tree it no longer receives mouseUp; a resize in progress is wrapped up here.
    func endResize() {
        guard isResizing else { return }
        isResizing = false
        initialWindowFrame = nil
        initialMouseLocation = nil
        lastDragSize = nil
        onResizeStateChange?(false)
    }

    private func clampedSize(_ proposed: CGSize, window: NSWindow) -> CGSize {
        let visibleFrame = FloatingPanelPlacementState.targetScreen(for: window).visibleFrame
        let origin = window.frame.origin
        let maxWidth = max(visibleFrame.maxX - origin.x, Limits.minWidth)
        let maxHeight = max(visibleFrame.maxY - origin.y, Limits.minHeight)
        return CGSize(
            width: ceil(min(max(proposed.width, Limits.minWidth), maxWidth)),
            height: ceil(min(max(proposed.height, Limits.minHeight), maxHeight))
        )
    }
}
