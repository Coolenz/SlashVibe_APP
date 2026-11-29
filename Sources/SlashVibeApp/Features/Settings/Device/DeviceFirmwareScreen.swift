import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI
import SlashVibeDeviceProtocols

/// A firmware screen on the Settings page: when the board changes it is handed to the renderer, and each frame the picture is taken and drawn.
/// It is not used when the renderer belongs to the simulated device, and a note says where to look instead. The caller guarantees the bundle carries the rendering library
/// (`DeviceFirmwareRenderer.shared` is non-nil); builds without it do not place this screen.
struct DeviceFirmwareScreen: View {
    let renderer: DeviceFirmwareRenderer
    let board: TaskBoardSnapshot
    @ObservedObject private var deviceWindow = DeviceWindowPresence.shared

    var body: some View {
        if deviceWindow.ownsRenderer {
            ZStack {
                Color.black
                Text(AppCopy.firmwarePreviewOnDeviceWindow)
                    .font(Typography.control(.medium))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Spacing.xxl)
            }
            .accessibilityElement(children: .combine)
        } else {
            RendererView(renderer: renderer, board: board)
        }
    }
}


private extension DeviceFirmwareScreen {
    struct RendererView: NSViewRepresentable {
        let renderer: DeviceFirmwareRenderer
        let board: TaskBoardSnapshot

        func makeNSView(context: Context) -> ScreenView { ScreenView(renderer: renderer) }

        func updateNSView(_ view: ScreenView, context: Context) { view.show(board) }
    }

    @MainActor
    final class ScreenView: NSView {
        private let renderer: DeviceFirmwareRenderer
        private var timer: Timer?
        private var image: CGImage?
        private var shownBoard: TaskBoardSnapshot?
        private var pushedEpoch: UInt64 = 0
        override var isFlipped: Bool { true }

        init(renderer: DeviceFirmwareRenderer) {
            self.renderer = renderer
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func show(_ board: TaskBoardSnapshot) {
            guard board != shownBoard else { return }
            shownBoard = board
            push(board)
            setAccessibilityLabel(AppCopy.samplePreviewAccessibility(board.cards.map(\.title).joined(separator: AppCopy.listSeparator)))
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            timer?.invalidate()
            timer = nil
            guard window != nil else { return }
            // The renderer is a singleton: when another screen used it first, returning to this one requires handing over the dashboard again.
            if let board = shownBoard { push(board) }
            timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            if let timer { RunLoop.main.add(timer, forMode: .common) }
        }

        private func push(_ board: TaskBoardSnapshot) {
            renderer.show(board, for: .settingsPreview)
            pushedEpoch = renderer.simulatorEpoch
        }

        private func tick() {
            guard window?.isVisible == true else { return }
            // After the simulated device has used the renderer, returning to this screen: hand over the dashboard again.
            if pushedEpoch != renderer.simulatorEpoch, let board = shownBoard { push(board) }
            guard let next = renderer.currentFrame() else { return }
            image = next
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.setFill()
            bounds.fill()
            guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: bounds)
            context.restoreGState()
        }
    }
}
