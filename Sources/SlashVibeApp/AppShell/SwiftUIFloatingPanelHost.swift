import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

enum SwiftUIFloatingPanelSizingMode: Equatable {
    case intrinsic
    case manual
}

/// Day/night appearance of a floating panel.
enum SwiftUIFloatingPanelAppearance: Equatable {
    /// Always night (panels that only have a night design, such as the recording capsule).
    case lockedDark
    /// Follows the app's day/night selection; synced when `AppAppearance.apply` switches.
    case followsApp
}

/// Hosts SwiftUI content in an `NSPanel` without fighting AppKit layout.
///
/// Panel dimensions come from `NSHostingController.preferredContentSize` (driven by SwiftUI
/// layout). Controllers must not call `setContentSize` from business-state subscribers —
/// that races SwiftUI's layout pass and triggers `layoutSubtreeIfNeeded` recursion warnings.
@MainActor
final class SwiftUIFloatingPanelHost<Content: View> {
    let panel: NSPanel
    let hostingController: NSHostingController<InterfaceLocalizedContent<Content>>
    private let placementState: FloatingPanelPlacementState?
    private let reposition: (NSPanel) -> Void
    private let sizingMode: SwiftUIFloatingPanelSizingMode
    private var pendingPreferredSize: NSSize?
    private var preferredSizeSyncScheduled = false

    init(
        rootView: Content,
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask = [.borderless, .nonactivatingPanel],
        canBecomeKey: Bool = false,
        placementState: FloatingPanelPlacementState? = nil,
        sizingMode: SwiftUIFloatingPanelSizingMode = .intrinsic,
        appearance: SwiftUIFloatingPanelAppearance = .lockedDark,
        configure: ((NSPanel, NSHostingController<InterfaceLocalizedContent<Content>>) -> Void)? = nil,
        reposition: @escaping (NSPanel) -> Void = { _ in }
    ) {
        let hostingController = FloatingPanelHostingController(rootView: InterfaceLocalizedContent(content: rootView))
        // Panel geometry follows preferredContentSize. Intrinsic constraints would
        // introduce a second window-size owner during AppKit layout.
        hostingController.sizingOptions = sizingMode == .intrinsic
            ? [.preferredContentSize]
            : [.intrinsicContentSize]
        hostingController.view.wantsLayer = true
        hostingController.view.layer?.backgroundColor = NSColor.clear.cgColor
        hostingController.view.layer?.isOpaque = false

        let panel = FloatingPanel(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        panel.canBecomeKeyOverride = canBecomeKey
        panel.followsAppAppearance = appearance == .followsApp
        // A root NSHostingView also resizes its window during windowDidLayout.
        // Containment leaves panel geometry with this host alone.
        let container = NSViewController()
        container.view = NSView(frame: NSRect(origin: .zero, size: contentRect.size))
        container.addChild(hostingController)
        hostingController.view.frame = container.view.bounds
        hostingController.view.autoresizingMask = [.width, .height]
        container.view.addSubview(hostingController.view)
        panel.contentViewController = container

        panel.orderOut(nil)

        if let contentView = panel.contentView {
            contentView.wantsLayer = true
            contentView.layer?.backgroundColor = NSColor.clear.cgColor
            contentView.layer?.isOpaque = false
        }

        Self.applyAppearance(appearance, panel: panel, hostingView: hostingController.view)

        self.panel = panel
        self.hostingController = hostingController
        self.placementState = placementState
        self.reposition = reposition
        self.sizingMode = sizingMode

        configure?(panel, hostingController)

        // Controllers may replace contentView chrome; re-assert the appearance after configure.
        Self.applyAppearance(appearance, panel: panel, hostingView: hostingController.view)

        hostingController.onPreferredContentSizeChange = { [weak self] size in
            guard let self, self.sizingMode == .intrinsic else { return }
            self.schedulePreferredSizeSync(size)
        }
    }

    private func schedulePreferredSizeSync(_ size: NSSize) {
        pendingPreferredSize = size
        guard !preferredSizeSyncScheduled else { return }
        preferredSizeSyncScheduled = true
        // preferredContentSize can change during layout; resize on the next turn
        // so NSWindow cannot synchronously re-enter that layout pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.preferredSizeSyncScheduled = false
            guard let size = self.pendingPreferredSize else { return }
            self.pendingPreferredSize = nil
            self.syncPanelToHostingPreferredSize(size, onlyWhenVisible: true)
        }
    }

    /// Align panel geometry with the hosting controller before presenting.
    func prepareForDisplay() {
        hostingController.view.layoutSubtreeIfNeeded()
        guard sizingMode == .intrinsic else { return }
        syncPanelToHostingPreferredSize(resolvedHostingContentSize(), onlyWhenVisible: false)
    }

    private func resolvedHostingContentSize() -> NSSize {
        let preferred = hostingController.preferredContentSize
        if preferred.width > 0, preferred.height > 0 {
            return preferred
        }

        return hostingController.sizeThatFits(
            in: NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
        )
    }

    private func syncPanelToHostingPreferredSize(_ size: NSSize, onlyWhenVisible: Bool) {
        if onlyWhenVisible, !panel.isVisible {
            return
        }
        guard size.width > 0, size.height > 0 else { return }

        let previousSize = panel.contentView?.frame.size ?? panel.frame.size
        guard previousSize != size || panel.contentView?.frame.size != size else {
            if let placementState {
                placementState.place(panel)
            } else {
                reposition(panel)
            }
            return
        }

        if panel.contentView?.frame.size != size {
            panel.setContentSize(size)
        }

        if let placementState {
            if previousSize != size, panel.isVisible {
                placementState.adjustForSizeChange(panel, previousSize: previousSize)
            } else {
                placementState.place(panel)
            }
        } else {
            reposition(panel)
        }
    }

    /// Panel appearance takes only the app's selection or the night lock and never inherits the system day/night (stroke, shadow, and focus ring would drift with it).
    private static func applyAppearance(
        _ mode: SwiftUIFloatingPanelAppearance,
        panel: NSPanel,
        hostingView: NSView
    ) {
        let appearance: NSAppearance?
        switch mode {
        case .lockedDark:
            appearance = AppAppearance.lockedOverlayAppearance
        case .followsApp:
            appearance = AppAppearance.nativeAppearance()
        }
        panel.appearance = appearance
        hostingView.appearance = appearance
        panel.contentView?.appearance = appearance
    }
}

@MainActor
private final class FloatingPanelHostingController<Content: View>: NSHostingController<Content> {
    var onPreferredContentSizeChange: ((NSSize) -> Void)?

    override var preferredContentSize: NSSize {
        didSet {
            guard oldValue != preferredContentSize else { return }
            onPreferredContentSizeChange?(preferredContentSize)
        }
    }
}

private final class FloatingPanel: NSPanel, AppAppearanceFollowingPanel {
    var canBecomeKeyOverride = false
    var followsAppAppearance = false

    override var canBecomeKey: Bool {
        canBecomeKeyOverride || super.canBecomeKey
    }
}
