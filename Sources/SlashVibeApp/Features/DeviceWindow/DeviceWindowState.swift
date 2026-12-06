import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

/// What the simulated keys in the window need: the simulated device, plugin state, and device availability.
@MainActor
final class DeviceWindowState: ObservableObject {
    /// Simulated device: the keys and joystick in the window go through it as the device's upstream input.
    var device: SimulatedDevice?
    /// The most recent picture of the built-in source.
    let builtinFrame = DeviceWindowBuiltinFrame()
    /// Plugin state: the plugin channel shows the picture of the plugin on the device slot.
    @Published var plugins: DevicePluginStore?
    /// Device availability: whether the simulated device is present is arbitrated by it, and the current endpoint is subscribed from it.
    var availability: DeviceServiceAvailabilityObserver?
    /// Whether the simulated device is currently taking over the device service; read-only when it is not. Written by the panel according to the current endpoint.
    @Published private(set) var isSimulatorActive = false
    @Published private(set) var isVoiceKeyHeld = false
    /// The simulated device's microphone: UID of the selected input device, empty string = not selected. When not selected the device's microphone is unavailable,
    /// and neither the plugin's deviceMic nor the Screen voice key can capture sound.
    @Published var microphoneUID = "" {
        didSet { defaults?.set(microphoneUID.isEmpty ? nil : microphoneUID, forKey: AppPreferenceKeys.DeviceWindow.microphoneUID) }
    }
    /// The simulated device's speaker: UID of the selected output device, empty string = not selected. When not selected neither plugin sound nor cue sounds are emitted.
    @Published var speakerUID = "" {
        didSet { defaults?.set(speakerUID.isEmpty ? nil : speakerUID, forKey: AppPreferenceKeys.DeviceWindow.speakerUID) }
    }
    /// Screen zoom; the toolbar and keys keep their size, the panel follows the content's size.
    @Published var scale: CGFloat = 1 {
        didSet { defaults?.set(Double(scale), forKey: AppPreferenceKeys.DeviceWindow.scale) }
    }
    @Published private(set) var inputDevices: [SlashVibeUACAudioDeviceDescriptor] = []
    @Published private(set) var outputDevices: [SlashVibeUACAudioDeviceDescriptor] = []
    private var defaults: UserDefaults?

    /// Injected by Composition into the preference store at `bind`: a previously selected device is read back from it.
    func bind(defaults: UserDefaults) {
        self.defaults = defaults
        microphoneUID = defaults.string(forKey: AppPreferenceKeys.DeviceWindow.microphoneUID) ?? ""
        speakerUID = defaults.string(forKey: AppPreferenceKeys.DeviceWindow.speakerUID) ?? ""
        let savedScale = defaults.double(forKey: AppPreferenceKeys.DeviceWindow.scale)
        scale = DeviceWindowSize.scales.contains(savedScale) ? savedScale : 1
    }

    /// Written by the panel according to the current endpoint: the simulated device takes over or yields.
    func setSimulatorActive(_ active: Bool) {
        isSimulatorActive = active
        // After input is turned off the keys in the window are disabled, and a held key cannot receive its release.
        if !active { device?.endSustainedInput() }
    }

    func refreshAudioDevices() {
        inputDevices = SlashVibeUACDeviceCatalog.availableInputDevices()
        outputDevices = SlashVibeUACDeviceCatalog.availableOutputDevices()
    }

    /// Keys in the window are the device's physical keys, hold-type like the physical keys: press reports a press edge, release reports a release edge. 2 confirm,
    /// 3 back; the voice key (KEY1) goes through setVoiceKey. The destination is decided by the simulated device according to its current display mode, the same rule
    /// as the real device.
    func setKey(_ key: Int, pressed: Bool) {
        switch (key, pressed) {
        case (2, true): device?.sendKey(.key2Down)
        case (2, false): device?.sendKey(.key2Up)
        case (3, true): device?.sendKey(.key3Down)
        case (3, false): device?.sendKey(.key3Up)
        default: preconditionFailure("Unsupported device window key \(key)")
        }
    }

    /// Arrow keys in the window are the device's joystick: a press is a change toward that direction, and a release is return-to-center.
    func setDirection(_ code: UInt16, pressed: Bool) {
        device?.sendJoystick(pressed ? SimulatedDevice.joystickDirection(keyCode: code) : .center)
    }

    /// Key 4 is the host's display source switch key and reports only the press edge.
    func pressSourceSwitch() {
        device?.sendSourceSwitch()
    }

    /// When a held key cannot receive its release (the panel loses keyboard focus): the device's keys and joystick return to released.
    func endSustainedInput() {
        device?.endSustainedInput()
    }

    /// Voice key = device KEY1: holding reports the press edge to start recording, and release reports the release edge to send (PTT);
    /// recording comes from the device-Screen branch of the dictation chain.
    func setVoiceKey(pressed: Bool) {
        guard isVoiceKeyHeld != pressed else { return }
        isVoiceKeyHeld = pressed
        device?.sendKey(pressed ? .key1Down : .key1Up)
    }

}
