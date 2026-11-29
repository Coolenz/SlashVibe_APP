import AppKit
import SlashVibeDeviceProtocols
import Combine
import SwiftUI

/// A nonactivating companion to System Settings. It never raises the onboarding window.
@MainActor
final class OnboardingSettingsGuide {
    enum Permission { case accessibility, screen, microphone }
    private var host: SwiftUIFloatingPanelHost<OnboardingSettingsGuideView>?
    private var dragHintHost: SwiftUIFloatingPanelHost<PermissionDragGestureHint>?
    private var timer: AnyCancellable?
    private var permission: Permission?
    private var isDragging = false
    private let layout = OnboardingSettingsGuideLayout()

    func show(_ permission: Permission) {
        dismiss()
        self.permission = permission
        let host = SwiftUIFloatingPanelHost(
            rootView: OnboardingSettingsGuideView(
                permission: permission,
                layout: layout,
                close: { [weak self] in self?.dismiss() },
                dragStarted: { [weak self] in self?.pauseDragHint() },
                dragEnded: { [weak self] in self?.resumeDragHint() }
            ),
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 100),
            configure: { panel, _ in
                panel.level = .floating
                panel.hidesOnDeactivate = false
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = false
                panel.isMovableByWindowBackground = false
                panel.collectionBehavior = [.fullScreenAuxiliary, .transient]
            },
            reposition: { [weak self] _ in self?.updatePosition() }
        )
        self.host = host
        if permission != .microphone && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            dragHintHost = SwiftUIFloatingPanelHost(
                rootView: PermissionDragGestureHint(layout: layout),
                contentRect: NSRect(x: 0, y: 0, width: 264, height: 320),
                sizingMode: .manual,
                configure: { panel, _ in
                    panel.level = .floating
                    panel.isOpaque = false
                    panel.backgroundColor = .clear
                    panel.hasShadow = false
                    panel.ignoresMouseEvents = true
                    panel.hidesOnDeactivate = false
                    panel.collectionBehavior = [.fullScreenAuxiliary, .transient]
                }
            )
        }
        host.prepareForDisplay()
        updatePosition()
        timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.updatePosition() }
    }

    func updateGranted(accessibility: Bool, screen: Bool, microphone: Bool) {
        switch permission {
        case .accessibility where accessibility, .screen where screen, .microphone where microphone: dismiss()
        default: break
        }
    }

    private func pauseDragHint() {
        isDragging = true
        dragHintHost?.panel.orderOut(nil)
    }

    private func resumeDragHint() {
        isDragging = false
        guard permission != nil else { return }
        layout.dragHintStartedAt = Date()
        updatePosition()
    }

    func dismiss() {
        isDragging = false
        timer?.cancel()
        timer = nil
        dragHintHost?.panel.orderOut(nil)
        dragHintHost = nil
        host?.panel.orderOut(nil)
        host = nil
        permission = nil
    }

    private func updatePosition() {
        guard let panel = host?.panel else { return }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == "com.apple.systempreferences",
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let bounds = windows.first(where: {
                  ($0[kCGWindowOwnerPID as String] as? Int) == Int(front.processIdentifier)
                      && ($0[kCGWindowLayer as String] as? Int) == 0
                      && (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Width"] ?? 0) > 400
              })?[kCGWindowBounds as String] as? [String: CGFloat],
              let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
              let desktopTop = NSScreen.screens.first?.frame.maxY else {
            if panel.isVisible { panel.orderOut(nil) }
            dragHintHost?.panel.orderOut(nil)
            return
        }
        let settings = NSRect(x: x, y: desktopTop - y - height, width: width, height: height)
        // Match the right-hand pane, rather than the entire Settings window including its sidebar.
        let paneLeft = settings.minX + settings.width * 0.32
        let guideWidth = max(320, settings.maxX - paneLeft)
        if abs(layout.width - guideWidth) > 1 { layout.width = guideWidth }
        let origin = NSPoint(
            x: settings.maxX - panel.frame.width,
            y: settings.minY - panel.frame.height - 8
        )
        if abs(panel.frame.minX - origin.x) > 1 || abs(panel.frame.minY - origin.y) > 1 {
            panel.setFrameOrigin(origin)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if !isDragging, let hint = dragHintHost?.panel,
           let source = layout.dragSource, let sourceWindow = source.window {
            let sourceFrame = sourceWindow.convertToScreen(source.convert(source.bounds, to: nil))
            guard sourceFrame.width > 0, sourceFrame.height > 0 else { return }
            let canvasBottom = sourceFrame.midY - 48
            // Extend beyond the guide into the actual Settings list. This window is
            // transparent and click-through, so it cannot obstruct permission controls.
            let hintFrame = NSRect(
                x: sourceFrame.minX - 48,
                y: canvasBottom,
                width: sourceFrame.width + 96,
                height: settings.minY + 144 - canvasBottom + 48
            )
            if hint.frame != hintFrame { hint.setFrame(hintFrame, display: true) }
            if !hint.isVisible { hint.orderFrontRegardless() }
        }
    }
}

@MainActor
private final class OnboardingSettingsGuideLayout: ObservableObject {
    weak var dragSource: NSView?
    @Published var width: CGFloat = 480
    @Published var dragHintStartedAt = Date()
}

private struct OnboardingSettingsGuideView: View {
    let permission: OnboardingSettingsGuide.Permission
    @ObservedObject var layout: OnboardingSettingsGuideLayout
    let close: () -> Void
    let dragStarted: () -> Void
    let dragEnded: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.Colors.logoAccent)
                Text(permission == .microphone ? CreatorCopy.permissionGuideMicrophone : CreatorCopy.permissionGuideDrag)
                    .font(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                SVIconButton.close(label: CreatorCopy.permissionGuideClose, action: close)
            }
            if permission != .microphone {
                PermissionApplicationDragSource(layout: layout, dragStarted: dragStarted, dragEnded: dragEnded)
                    .frame(height: 44)
                .accessibilityLabel(CreatorCopy.permissionGuideDrag)
            }
        }
        .foregroundStyle(Theme.Colors.textPrimary)
        .padding(12).frame(width: layout.width)
        .help(CreatorCopy.permissionGuideToggle)
        .floatingPanelSurface()
    }
}

/// Shared by the real drag source and the animated copy so their appearance stays identical.
private struct PermissionApplicationDragRow: View {
    private let appIcon = NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: appIcon)
                .resizable().scaledToFit().frame(width: 28, height: 28)
            Text(verbatim: "SlashVibe").font(.system(size: 15, weight: .medium))
            Spacer()
            Image(systemName: "hand.draw").foregroundStyle(Theme.Colors.textMuted)
        }
        .foregroundStyle(Theme.Colors.textPrimary)
        .padding(8)
        .background(Theme.Colors.cardFill, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Supply a point-for-point snapshot instead of SwiftUI's automatic drag preview.
private struct PermissionApplicationDragSource: NSViewRepresentable {
    let layout: OnboardingSettingsGuideLayout
    let dragStarted: () -> Void
    let dragEnded: () -> Void

    func makeNSView(context: Context) -> PermissionDragSourceView {
        let view = PermissionDragSourceView(dragStarted: dragStarted, dragEnded: dragEnded)
        layout.dragSource = view
        return view
    }

    func updateNSView(_ view: PermissionDragSourceView, context: Context) {
        view.dragStarted = dragStarted
        view.dragEnded = dragEnded
    }
}

private final class PermissionDragSourceView: NSView, NSDraggingSource {
    var dragStarted: () -> Void
    var dragEnded: () -> Void
    private var mouseDownPoint: NSPoint?

    init(dragStarted: @escaping () -> Void, dragEnded: @escaping () -> Void) {
        self.dragStarted = dragStarted
        self.dragEnded = dragEnded
        super.init(frame: .zero)
        let content = NSHostingView(rootView: PermissionApplicationDragRow())
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 4 else { return }
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else {
            preconditionFailure("Cannot render permission drag preview")
        }
        cacheDisplay(in: bounds, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        // Preserve the grab point as well as the original container's dimensions.
        let frame = bounds.offsetBy(dx: current.x - start.x, dy: current.y - start.y)
        item.setDraggingFrame(frame, contents: image)
        mouseDownPoint = nil
        dragStarted()
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.draggingFormation = .none
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragEnded()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Click-through demonstration spanning the guide and the Settings list.
private struct PermissionDragGestureHint: View {
    @ObservedObject var layout: OnboardingSettingsGuideLayout

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                let cycle = max(0, timeline.date.timeIntervalSince(layout.dragHintStartedAt))
                    .truncatingRemainder(dividingBy: 2.8)
                let progress = min(1, max(0, (cycle - 0.35) / 1.25))
                let eased = progress * progress * (3 - 2 * progress)
                let fadeIn = min(1, cycle / 0.25)
                let fadeOut = max(0, 1 - (cycle - 1.65) / 0.35)
                PermissionApplicationDragRow()
                    .frame(width: max(0, geometry.size.width - 96))
                    .overlay(alignment: .leading) {
                        Image(systemName: "hand.point.up.left.fill")
                            .font(.system(size: 25, weight: .regular))
                            .foregroundStyle(.white)
                            .offset(x: 8, y: 16)
                    }
                    .opacity(0.48 * fadeIn * fadeOut)
                    .position(
                        x: geometry.size.width / 2,
                        y: (geometry.size.height - 48) * (1 - eased) + 48 * eased
                    )
            }
        }
    }
}
