import AppKit
import SwiftUI
import Testing
@testable import SlashVibeApp

/// AgentIslandOverlayController: an open request arriving while a drag holds the panel is executed after release; after collapse
/// the orb returns to an interactive collapsed state.
@Suite @MainActor
struct AgentIslandOverlayControllerTests {

    @Test(
        .bug(
            id: "agent-island-open-during-orb-drag-loses-mouse-up",
            "Auto-expands while dragging the orb, the drag handle is removed mid-drag, the release is never received, and the drag state is stuck forever"
        )
    )
    func openDuringOrbDragEndsDragOnRelease() async throws {
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let defaults = env.defaults
        defaults.set(true, forKey: AppPreferenceKeys.AgentIsland.enabled)

        let model = env.makeModel()
        let existing = Set(islandPanels())
        let controller = AgentIslandOverlayController(model: model, defaults: defaults)
        defer { controller.deactivate() }

        controller.activate()
        let panel = try #require(islandPanels().first { !existing.contains($0) })
        try await eventually { dragHandles(in: panel).count == 1 }
        let handle = try #require(dragHandles(in: panel).first)

        // The test does not move the real cursor: the threshold is zeroed, zero displacement enters a drag, and the drag end point sets the window position directly.
        handle.movementThreshold = 0
        let point = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        panel.sendEvent(try #require(mouseEvent(.leftMouseDown, at: point, in: panel)))
        panel.sendEvent(try #require(mouseEvent(.leftMouseDragged, at: point, in: panel)))
        try #require(model.isDragging)
        let screen = FloatingPanelPlacementState.targetScreen(for: panel)
        panel.setFrameOrigin(NSPoint(
            x: screen.frame.maxX - 148,
            y: screen.visibleFrame.minY + 60
        ))

        // Auto-expand of the first snapshot goes through the same presentationState mutation as togglePeek.
        model.togglePeek()
        // Hold without releasing, wait for the open request to land before releasing; when the handle is still in the window, wait until timeout.
        await until(timeout: .milliseconds(200)) { handle.window == nil }
        panel.sendEvent(try #require(mouseEvent(.leftMouseUp, at: point, in: panel)))

        try await eventually { containsResizeGrip(panel.contentView) }
        try await settleFrame(of: panel)

        #expect(model.isDragging == false, "Drag did not end after release")
        #expect(
            screen.frame.contains(panel.frame),
            "Panel extends beyond the screen: \(panel.frame), screen \(screen.frame)"
        )
    }

    @Test(
        .bug(
            id: "agent-island-orb-dead-after-close",
            "After expanding then collapsing, the drag handle is not re-attached, the orb stays on its last frame, and neither click nor drag responds"
        )
    )
    func orbReopensAfterClose() async throws {
        let env = IslandProjectionEnv()
        defer { env.cleanup() }
        let defaults = env.defaults
        defaults.set(true, forKey: AppPreferenceKeys.AgentIsland.enabled)

        let model = env.makeModel()
        let existing = Set(islandPanels())
        let controller = AgentIslandOverlayController(model: model, defaults: defaults)
        defer { controller.deactivate() }

        controller.activate()
        let panel = try #require(islandPanels().first { !existing.contains($0) })
        try await eventually { dragHandles(in: panel).count == 1 }

        // Click the orb to expand, then click the title bar to collapse; wait for the window to shrink back to orb size and the collapsed-state handle to attach.
        try click(try #require(dragHandles(in: panel).first), in: panel)
        try await eventually { containsResizeGrip(panel.contentView) }
        try await settleFrame(of: panel)
        try click(try #require(dragHandles(in: panel).first), in: panel)
        let orbSize = CGSize(width: AgentIslandView.collapsedDiameter, height: AgentIslandView.collapsedDiameter)
        try await eventually {
            panel.frame.size == orbSize && dragHandles(in: panel).count == 1
        }

        // The orb after collapse is still in collapsed state: clicking again can expand it again.
        try click(try #require(dragHandles(in: panel).first), in: panel)
        try await eventually { containsResizeGrip(panel.contentView) }
        #expect(model.isPeekOpen)
    }
}

/// Press and release at the handle center (zero displacement, i.e. a tap).
@MainActor
private func click(_ handle: IslandDragHandleView, in panel: NSPanel) throws {
    let point = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
    panel.sendEvent(try #require(mouseEvent(.leftMouseDown, at: point, in: panel)))
    panel.sendEvent(try #require(mouseEvent(.leftMouseUp, at: point, in: panel)))
}

/// Polls until the condition holds or times out; does not throw on timeout.
@MainActor
private func until(
    timeout: Duration,
    pollInterval: Duration = .milliseconds(20),
    _ predicate: @escaping @MainActor () -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !predicate(), clock.now < deadline {
        try? await clock.sleep(for: pollInterval)
    }
}

@MainActor
private func settleFrame(of panel: NSPanel) async throws {
    var stable = 0
    var last = panel.frame
    try await eventually {
        stable = panel.frame == last ? stable + 1 : 0
        last = panel.frame
        return stable >= 5
    }
}

@MainActor
private func eventually(
    timeout: Duration = .seconds(5),
    pollInterval: Duration = .milliseconds(20),
    _ predicate: @escaping @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if predicate() { return }
        try await clock.sleep(for: pollInterval)
    }
    throw OverlayControllerTestFailure.timeout
}

private enum OverlayControllerTestFailure: Error {
    case timeout
}

@MainActor
private func islandPanels() -> [NSPanel] {
    NSApplication.shared.windows.compactMap { window in
        let hostsIsland = window.contentView?.subviews.contains {
            $0 is NSHostingView<InterfaceLocalizedContent<AgentIslandView>>
        } == true
        return hostsIsland ? window as? NSPanel : nil
    }
}

@MainActor
private func dragHandles(in panel: NSPanel) -> [IslandDragHandleView] {
    func descend(_ view: NSView, into handles: inout [IslandDragHandleView]) {
        if let handle = view as? IslandDragHandleView { handles.append(handle) }
        for subview in view.subviews { descend(subview, into: &handles) }
    }
    var handles: [IslandDragHandleView] = []
    if let content = panel.contentView { descend(content, into: &handles) }
    return handles
}

@MainActor
private func containsResizeGrip(_ view: NSView?) -> Bool {
    guard let view else { return false }
    return view is IslandResizeHandleView || view.subviews.contains { containsResizeGrip($0) }
}

@MainActor
private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, in panel: NSPanel) -> NSEvent? {
    NSEvent.mouseEvent(
        with: type,
        location: point,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: panel.windowNumber,
        context: nil,
        eventNumber: 1,
        clickCount: 1,
        pressure: type == .leftMouseUp ? 0 : 1
    )
}
