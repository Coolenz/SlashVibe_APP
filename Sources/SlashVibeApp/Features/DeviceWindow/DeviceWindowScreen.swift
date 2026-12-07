import AppKit
import SlashVibeApplication
import SwiftUI

/// The screen inside the simulated device: an 800 × 480 picture drawn by the real firmware rendering library, which is used here only to fetch frames. On-screen intents and
/// page turns are sent up by the simulated device. The keyboard is the device's physical input and is handed to the simulated device at the panel layer (`DeviceWindowPanel`), independent of whether the screen
/// shows the built-in or the plugin picture.
struct DeviceWindowScreen: NSViewRepresentable {
    let renderer: DeviceFirmwareRenderer
    let device: SimulatedDevice
    let builtinFrame: DeviceWindowBuiltinFrame
    /// Whether the simulated device is currently taking over the device service: only then does the firmware's cue sound come out of its speaker.
    var isSimulatorActive: Bool

    func makeNSView(context: Context) -> ScreenView {
        ScreenView(renderer: renderer, device: device, builtinFrame: builtinFrame)
    }

    func updateNSView(_ view: ScreenView, context: Context) {
        view.update(isSimulatorActive: isSimulatorActive)
    }

    @MainActor
    final class ScreenView: NSView {
        private let renderer: DeviceFirmwareRenderer
        private let device: SimulatedDevice
        private let builtinFrame: DeviceWindowBuiltinFrame
        private var timer: Timer?
        private var image: CGImage?
        private var isSimulatorActive = false
        /// 30 frames per second: firmware animations (the breathing dot while working) keep changing, and at 60 frames rendering and copying frames take about a third of one core.
        private static let frameInterval: TimeInterval = 1 / 30

        override var isFlipped: Bool { true }

        init(renderer: DeviceFirmwareRenderer, device: SimulatedDevice, builtinFrame: DeviceWindowBuiltinFrame) {
            self.renderer = renderer
            self.device = device
            self.builtinFrame = builtinFrame
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(AppCopy.deviceWindowTitle)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not available") }

        func update(isSimulatorActive: Bool) {
            self.isSimulatorActive = isSimulatorActive
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            timer?.invalidate()
            timer = nil
            guard let window else { return }
            if let next = builtinFrame.imageOnAppear(takeFrame: currentFrame) {
                show(next)
            }
            timer = Timer.scheduledTimer(withTimeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            if let timer { RunLoop.main.add(timer, forMode: .common) }
        }

        private func tick() {
            // Do not render when the window is fully covered, minimized, or on another desktop. A launch that takes the debug keys
            // from standard input is the exception: nobody is at its window, and the firmware runs only while frames are rendered.
            guard let window, window.isVisible else { return }
            #if DEBUG
            let debugInput = DebugDeviceInputComposition.isEnabled
            #else
            let debugInput = false
            #endif
            guard debugInput || window.occlusionState.contains(.visible) else { return }
            if let next = currentFrame() {
                show(next)
            }
            device.pollRenderer()
            // Sound only when the simulated device has taken over the device service: after yielding to the real device, cue sounds are played by the real device itself.
            DeviceWindowSound.shared.poll(speaker: isSimulatorActive ? device.speaker : nil)
        }

        private func currentFrame() -> CGImage? {
            renderer.currentFrame(keepIntents: true)
        }

        /// Shows a picture and keeps it: when the rendering library redraws nothing, the kept picture is what the screen shows.
        private func show(_ next: CGImage) {
            image = next
            builtinFrame.keep(next)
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
