import Foundation
import SlashVibeApplication
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp

/// Stands in for the simulated device window (`DeviceWindowScreen` and its keys) in a test that drives the real screen firmware.
///
/// `show()` does what the window does when it appears: it hands the simulated device the rendering library and starts rendering,
/// 30 times a second — a frame first, then the intents the frame produced. The key methods are the user's hands: the same calls the
/// window's keys make (`DeviceWindowState`). `waitUntilThePictureStandsStill()` is the user's eyes right after a page opened: the page
/// takes its content in, the firmware drops keys meanwhile, and the user waits for the picture to stand still before the first key.
@MainActor
final class SimulatedScreen {
    /// 30 frames a second, the window's own interval.
    private static let interval: Duration = .milliseconds(33)
    /// Beats without a new frame after which the picture counts as still: half a second at the window's rate.
    private static let stillBeats = 15

    private let renderer: DeviceFirmwareRenderer
    private let device: SimulatedDevice
    private var task: Task<Void, Never>?
    /// Beats since the last new frame or the last key.
    private(set) var quietBeats = 0

    var isShowingDetail: Bool { renderer.isShowingDetail() }
    /// The session the firmware has focused.
    var focusedTaskID: UInt64 { renderer.focusedTaskID() }

    init(renderer: DeviceFirmwareRenderer, device: SimulatedDevice) {
        self.renderer = renderer
        self.device = device
    }

    /// The window appears: the simulated device takes the rendering library, and the screen starts rendering.
    func show() {
        device.takeRenderer()
        task = Task { @MainActor [weak self] in
            // wait-exempt: the screen's render loop, thirty frames a second: it paces work and waits for nothing.
            while !Task.isCancelled {
                self?.beat()
                do { try await Task.sleep(for: Self.interval) } catch { return }
            }
        }
    }

    /// The window collapses: rendering stops and the rendering library is handed back.
    func collapse() {
        task?.cancel()
        task = nil
        device.releaseRenderer()
    }

    /// Waits until the picture has stood still since the last key; records an issue and returns false when it never does.
    func waitUntilThePictureStandsStill() async -> Bool {
        let beats = Self.stillBeats
        return await eventuallyHolds("the picture stands still") {
            await MainActor.run { self.quietBeats >= beats }
        }
    }

    /// A tap of the joystick, as an arrow key on the window: the direction, then back to center.
    func tapJoystick(_ direction: ScreenJoystickDirection) {
        noteKey()
        device.sendJoystick(direction)
        device.sendJoystick(.center)
    }

    /// A click of KEY2, the confirm key (Return to the firmware): the press edge, then the release edge.
    func clickConfirmKey() {
        noteKey()
        device.sendKey(.key2Down)
        device.sendKey(.key2Up)
    }

    private func noteKey() {
        quietBeats = 0
    }

    /// One beat, as the window's `tick`.
    private func beat() {
        quietBeats = renderer.currentFrame(keepIntents: true) == nil ? quietBeats + 1 : 0
        device.pollRenderer()
    }
}
