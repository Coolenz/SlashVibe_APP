import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

/// Island-only panel drag: first-mouse, threshold, live clamp, click-vs-drag.
/// Does not replace shared `PanelDragHandle` used by Recording.
struct IslandPanelDragHandle: NSViewRepresentable {
    var movementThreshold: CGFloat = 4
    var onDragStateChange: ((Bool) -> Void)?
    var onDragEnded: (NSPoint) -> Void
    var onClick: (() -> Void)?

    func makeNSView(context: Context) -> IslandDragHandleView {
        IslandDragHandleView(
            movementThreshold: movementThreshold,
            onDragStateChange: onDragStateChange,
            onDragEnded: onDragEnded,
            onClick: onClick
        )
    }

    func updateNSView(_ nsView: IslandDragHandleView, context: Context) {
        nsView.movementThreshold = movementThreshold
        nsView.onDragStateChange = onDragStateChange
        nsView.onDragEnded = onDragEnded
        nsView.onClick = onClick
    }

    static func dismantleNSView(_ nsView: IslandDragHandleView, coordinator: ()) {
        nsView.endDrag()
    }
}

final class IslandDragHandleView: NSView {
    var movementThreshold: CGFloat
    var onDragStateChange: ((Bool) -> Void)?
    var onDragEnded: (NSPoint) -> Void
    var onClick: (() -> Void)?

    private var initialWindowOrigin: NSPoint?
    private var initialMouseLocation: NSPoint?
    private var isDragging = false

    init(
        movementThreshold: CGFloat,
        onDragStateChange: ((Bool) -> Void)?,
        onDragEnded: @escaping (NSPoint) -> Void,
        onClick: (() -> Void)?
    ) {
        self.movementThreshold = movementThreshold
        self.onDragStateChange = onDragStateChange
        self.onDragEnded = onDragEnded
        self.onClick = onClick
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

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        initialWindowOrigin = window.frame.origin
        initialMouseLocation = NSEvent.mouseLocation
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window,
              let initialWindowOrigin,
              let initialMouseLocation
        else { return }

        let current = NSEvent.mouseLocation
        let dx = current.x - initialMouseLocation.x
        let dy = current.y - initialMouseLocation.y

        if !isDragging {
            let distance = hypot(dx, dy)
            guard distance >= movementThreshold else { return }
            isDragging = true
            onDragStateChange?(true)
        }

        let proposed = NSPoint(
            x: initialWindowOrigin.x + dx,
            y: initialWindowOrigin.y + dy
        )
        let screen = FloatingPanelPlacementState.targetScreen(for: window)
        let clamped = FloatingPanelPlacementState.clampOrigin(
            proposed,
            for: window.frame.size,
            in: screen.visibleFrame
        )
        window.setFrameOrigin(clamped)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            initialWindowOrigin = nil
            initialMouseLocation = nil
        }
        guard let window else { return }

        if isDragging {
            isDragging = false
            onDragStateChange?(false)
            onDragEnded(window.frame.origin)
            return
        }

        onClick?()
    }

    /// After the handle is removed from the view tree it no longer receives mouseUp; a drag in progress is wrapped up here.
    func endDrag() {
        guard isDragging else { return }
        isDragging = false
        initialWindowOrigin = nil
        initialMouseLocation = nil
        onDragStateChange?(false)
    }
}
