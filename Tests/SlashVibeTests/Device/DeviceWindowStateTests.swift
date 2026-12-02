import Foundation
@testable import SlashVibeApplication
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp

/// Key and arrow-key presses in the window are the device's physical input: press and release are separate edges, and the device holds for as long as the key is held.
@MainActor
@Suite
struct DeviceWindowStateTests {
    @Test(.bug(id: "simulated-window-keys-were-taps",
               "The simulated device window's keys send only an 80 ms tap, so holding an arrow key cannot play a game once a plugin is on screen"))
    func windowKeysAreHeldForAsLongAsTheyArePressed() async {
        let renderer = MirrorRendererStub()
        let device = SimulatedDevice(renderer: renderer)
        await device.activate(bindingGeneration: EndpointBindingGeneration(rawValue: 1))
        device.takeRenderer()
        let state = DeviceWindowState()
        state.device = device
        state.setSimulatorActive(true)

        // Key 2: press reports the down edge; release reports the up edge.
        state.setKey(2, pressed: true)
        #expect(renderer.keys == [.key2Down])
        state.setKey(2, pressed: false)
        #expect(renderer.keys == [.key2Down, .key2Up])

        // Arrow keys: press tilts the joystick that way; release centers it.
        state.setDirection(124, pressed: true)
        #expect(renderer.joysticks == [.right])
        state.setDirection(124, pressed: false)
        #expect(renderer.joysticks == [.right, .center])

        // Panel loses keyboard focus: held arrow keys return to released.
        state.setDirection(125, pressed: true)
        state.endSustainedInput()
        #expect(renderer.joysticks == [.right, .center, .down, .center])
    }

    @Test func screenSizeIsRememberedAcrossLaunches() throws {
        let suite = "DeviceWindowStateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = DeviceWindowState()
        first.bind(defaults: defaults)
        #expect(first.scale == 1)
        first.scale = 2

        let relaunched = DeviceWindowState()
        relaunched.bind(defaults: defaults)
        #expect(relaunched.scale == 2)

        // A size the menu does not offer falls back to 1×.
        defaults.set(7.0, forKey: AppPreferenceKeys.DeviceWindow.scale)
        let tampered = DeviceWindowState()
        tampered.bind(defaults: defaults)
        #expect(tampered.scale == 1)
    }
}

/// Stand-in for the firmware screen: records the key edges and joystick directions the dashboard page receives.
@MainActor
private final class MirrorRendererStub: DeviceMirrorRenderer {
    private(set) var keys: [ScreenPhysicalInputKind] = []
    private(set) var joysticks: [ScreenJoystickDirection] = []

    func beginDeviceMirrorSession() {}
    func resetDeviceMirrorSession() {}
    func submit(downlink payload: Data, frameSequence: UInt64) -> Bool { true }

    func takeIntent() -> ScreenSemanticInteractionAction? { nil }

    func isShowingDetail() -> Bool { false }
    func focusedTaskID() -> UInt64 { 0 }
    func key(_ kind: ScreenPhysicalInputKind) { keys.append(kind) }
    func joystick(_ direction: ScreenJoystickDirection) { joysticks.append(direction) }
}
