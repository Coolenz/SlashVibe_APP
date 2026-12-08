import AppKit
import Combine
import SlashVibeInfrastructure
import SwiftUI

/// Agent Island panel: a debugging display surface, started and stopped by the Settings › Developer switch (off by default);
/// the display surface regular users see is the device screen (physical Screen and simulated device). This controller also starts and stops, along with the launch
/// gate, the island model (session card data, unread state and jumping are provided by it) and the simulated device.
///
/// The panel window frame is written only by `layoutPanel(for:)`, with its size taken from the open/close state
/// (`AgentIslandMotionController.RenderState.canvasSize`). The drag handle and the resize handle do not write the
/// frame while they hold it, and open/close cannot start during that time either (`AgentIslandView.synchronizeMotion`). After a state change,
/// a gesture ending, a screen parameter change, or a frame change from any source, it is recomputed from the state.
@MainActor
final class AgentIslandOverlayController: AgentIslandLifecycle {
    private let model: AgentIslandModel
    private let motion: AgentIslandMotionController
    private let panelHost: SwiftUIFloatingPanelHost<AgentIslandView>
    private let placementState: FloatingPanelPlacementState
    private let defaults: UserDefaults
    private var cancellables = Set<AnyCancellable>()
    /// Whether the launch gate is active: the switch only presents the panel while active.
    private var isActivated = false

    /// Source that makes the panel recompute from state; used only for logging.
    private enum PanelDisturbance: String {
        case gestureEnded
        case screenChanged
        case frameChanged
    }

    private var panel: NSPanel { panelHost.panel }

    init(model: AgentIslandModel, defaults: UserDefaults) {
        let initialSize = CGSize(width: AgentIslandView.collapsedDiameter, height: AgentIslandView.collapsedDiameter)
        let placementState = FloatingPanelPlacementState(anchor: .topCenter(offset: 14))
        let motion = AgentIslandMotionController(
            initialPresentation: model.presentationState,
            initialSize: initialSize
        )

        self.model = model
        self.motion = motion
        self.placementState = placementState
        self.defaults = defaults
        self.panelHost = SwiftUIFloatingPanelHost(
            rootView: AgentIslandView(
                model: model,
                motion: motion,
                onDragEnded: { origin in
                    placementState.recordUserPlacedOrigin(origin)
                },
                onDragStateChange: { dragging in
                    model.setDragging(dragging)
                }
            ),
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            canBecomeKey: true,
            placementState: placementState,
            sizingMode: .manual,
            appearance: .followsApp,
            configure: { panel, _ in
                panel.isFloatingPanel = true
                panel.level = .statusBar
                panel.backgroundColor = .clear
                panel.isOpaque = false
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.ignoresMouseEvents = false
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            }
        )

        motion.anchorResolver = { [weak self] in
            guard let self else { return .leading }
            // The orb is attached to the canvas's anchor corner; with a fast reversed open/close the canvas may still be at its expanded size, so take the center by corner.
            let frame = self.panel.frame
            let radius = AgentIslandView.collapsedDiameter / 2
            let circleMidX = self.motion.anchor == .leading
                ? frame.minX + radius
                : frame.maxX - radius
            let screen = FloatingPanelPlacementState.targetScreen(for: self.panel)
            return IslandExpansionAnchor.resolve(
                circleMidX: circleMidX,
                screenMidX: screen.visibleFrame.midX
            )
        }

        // The Settings › Developer switch takes effect immediately: any defaults change re-decides presentation.
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPresentation() }
        }

        // `$renderState` emits in willSet. The window frame cannot be changed in the same call stack as the state change:
        // the window size change is nested inside SwiftUI's change notification, and the update right after it is lost (after collapsing, the drag handle
        // is not reattached, the orb stays on its last frame, and drag does not respond). Push it to the next run loop turn and read the current
        // state, not the one at emission time.
        motion.$renderState
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.layoutPanelForCurrentState() }
            .store(in: &cancellables)
        // After a gesture ending, a screen parameter change, or a frame change from any source, the panel frame may drift from the value
        // for the state: recompute from the state.
        model.$isDragging
            .combineLatest(model.$isResizing)
            .dropFirst()
            .filter { dragging, resizing in !dragging && !resizing }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayoutPanel(after: .gestureEnded) }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayoutPanel(after: .screenChanged) }
            .store(in: &cancellables)
        Publishers.Merge(
            NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: panel),
            NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.relayoutPanel(after: .frameChanged) }
        .store(in: &cancellables)
    }

    /// Start consuming snapshots when the launch gate activates, and open the simulated device (not opened if the user hid it).
    func activate() {
        model.activate()
        isActivated = true
        refreshPresentation()
        DeviceWindowPanel.shared.showOnActivation()
    }

    /// Gate disabled (signed out / onboarding not finished): stop consuming snapshots and collapse the panel and the simulated device.
    func deactivate() {
        model.deactivate()
        isActivated = false
        panel.orderOut(nil)
        DeviceWindowPanel.shared.hideOnDeactivation()
    }

    /// The switch only takes effect while the launch gate is active; turning it off collapses the panel.
    private func refreshPresentation() {
        guard isActivated else { return }
        if defaults.bool(forKey: AppPreferenceKeys.AgentIsland.enabled) {
            show()
        } else {
            panel.orderOut(nil)
        }
    }

    private func show() {
        panelHost.prepareForDisplay()
        if !panel.isVisible {
            // Position only on the first presentation: once shown, any defaults change reaches here, and re-centering
            // would move the orb parked at the anchor corner.
            placementState.place(panel)
            FloatingPanelAnimator.present(panel)
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// Recompute after an open/close state change. Unlike `relayoutPanel(after:)`, the window size lagging behind the state at this moment
    /// is expected, and it is not recorded as an error of "frame modified externally".
    private func layoutPanelForCurrentState() {
        layoutPanel(for: motion.renderState)
    }

    /// Recompute from state after a disturbance. At rest, a window size that does not match the state means the frame was modified outside this controller:
    /// leave a record, then correct it.
    private func relayoutPanel(after disturbance: PanelDisturbance) {
        let state = motion.renderState
        if !state.isTransitioning, panel.frame.size != state.canvasSize {
            SlashVibeLog.log(
                "Island panel frame corrected after \(disturbance.rawValue): \(panel.frame) differs from canvas \(state.canvasSize)",
                category: .ui,
                level: .error
            )
        }
        layoutPanel(for: state)
    }

    /// The only write point for the panel window frame. Both expand and collapse keep the upper corner where the orb sits (the anchor corner) fixed, and stay within
    /// the visible screen area; not written while a gesture holds the frame, and not written when equal to the current frame.
    private func layoutPanel(for state: AgentIslandMotionController.RenderState) {
        guard !model.isDragging, !model.isResizing else { return }
        let size = state.canvasSize
        let currentFrame = panel.frame
        let anchoredX = motion.anchor == .leading ? currentFrame.minX : currentFrame.maxX - size.width
        let screen = FloatingPanelPlacementState.targetScreen(for: panel)
        let origin = FloatingPanelPlacementState.clampOrigin(
            NSPoint(x: anchoredX, y: currentFrame.maxY - size.height),
            for: size,
            in: screen.visibleFrame
        )
        let frame = NSRect(origin: origin, size: size)
        guard frame != currentFrame else { return }

        panel.setFrame(frame, display: false)
        if placementState.userPlacedOrigin != nil {
            placementState.recordUserPlacedOrigin(origin)
        }
    }
}
