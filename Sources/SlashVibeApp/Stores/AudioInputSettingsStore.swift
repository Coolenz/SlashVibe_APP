import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure

/// The dictation microphone policy and the Mac input device the Mac microphone means (docs/adr/0013-dictation-microphone-policy.md).
/// The policy is stored under the key that held the whole input selection before policies existed: a value there that names no
/// policy is a device identifier from that time, and on first read it is moved to `macDeviceUID`
/// (docs/modules/App/persistent-state.md).
@MainActor
final class AudioInputSettingsStore: ObservableObject, @unchecked Sendable {
    nonisolated static let selectedDeviceUIDDefaultsKey = AppPreferenceKeys.AudioInput.selectedDeviceUID
    nonisolated static let macDeviceUIDDefaultsKey = AppPreferenceKeys.AudioInput.macDeviceUID

    struct AvailabilitySnapshot: Equatable {
        var availableDevices: [SlashVibeUACAudioDeviceDescriptor] = []
        var slashVibeUACDevice: SlashVibeUACAudioDeviceDescriptor?
    }

    @Published private(set) var availability = AvailabilitySnapshot()
    @Published var microphonePolicy: DictationMicrophonePolicy {
        didSet {
            defaults.set(microphonePolicy.rawValue, forKey: Self.selectedDeviceUIDDefaultsKey)
        }
    }
    /// The Mac input device the Mac microphone means; nil = the Mac's default input. Chosen under developer mode.
    @Published var macMicrophoneDeviceUID: String? {
        didSet {
            if let macMicrophoneDeviceUID {
                defaults.set(macMicrophoneDeviceUID, forKey: Self.macDeviceUIDDefaultsKey)
            } else {
                defaults.removeObject(forKey: Self.macDeviceUIDDefaultsKey)
            }
        }
    }

    private let defaults: UserDefaults
    private let availableDevicesProvider: () -> [SlashVibeUACAudioDeviceDescriptor]

    init(
        defaults: UserDefaults,
        availableDevicesProvider: @escaping () -> [SlashVibeUACAudioDeviceDescriptor] = {
            SlashVibeUACDeviceCatalog.availableInputDevices()
        }
    ) {
        self.defaults = defaults
        self.availableDevicesProvider = availableDevicesProvider
        let stored = defaults.string(forKey: Self.selectedDeviceUIDDefaultsKey)
        microphonePolicy = DictationMicrophonePolicy(storedValue: stored) ?? .automatic
        // The input selection of an earlier version named one Mac device and followed the trigger for the device key: that is
        // the automatic policy with this device as the Mac microphone.
        if DictationMicrophonePolicy(storedValue: stored) == nil, let stored,
           defaults.object(forKey: Self.macDeviceUIDDefaultsKey) == nil {
            defaults.set(stored, forKey: Self.macDeviceUIDDefaultsKey)
            defaults.set(DictationMicrophonePolicy.automatic.rawValue, forKey: Self.selectedDeviceUIDDefaultsKey)
        }
        macMicrophoneDeviceUID = defaults.string(forKey: Self.macDeviceUIDDefaultsKey)
        refreshAvailableDevices()
    }

    var availableDevices: [SlashVibeUACAudioDeviceDescriptor] { availability.availableDevices }
    var slashVibeUACDevice: SlashVibeUACAudioDeviceDescriptor? { availability.slashVibeUACDevice }

    func refreshAvailableDevices() {
        let devices = availableDevicesProvider()
        let nextAvailability = AvailabilitySnapshot(
            availableDevices: devices,
            slashVibeUACDevice: SlashVibeUACDeviceCatalog.matchingSlashVibeUAC(in: devices)
        )
        if availability != nextAvailability {
            availability = nextAvailability
        }

        // A device that is gone is not left as the Mac microphone: the Mac's default input is used.
        if let macMicrophoneDeviceUID, !devices.contains(where: { $0.uid == macMicrophoneDeviceUID }) {
            self.macMicrophoneDeviceUID = nil
        }
    }

    func setMicrophonePolicy(_ policy: DictationMicrophonePolicy) {
        microphonePolicy = policy
    }

    func selectMacMicrophoneDevice(uid: String) {
        macMicrophoneDeviceUID = uid
    }

    func useMacDefaultInput() {
        macMicrophoneDeviceUID = nil
    }

    nonisolated static func microphonePolicy(from defaults: UserDefaults) -> DictationMicrophonePolicy {
        DictationMicrophonePolicy(storedValue: defaults.string(forKey: selectedDeviceUIDDefaultsKey)) ?? .automatic
    }

    /// The Mac input device chosen under developer mode; nil = the Mac's default input. Until the store has run, a device identifier
    /// left under the policy key by an earlier version still counts.
    nonisolated static func preferredDeviceUID(from defaults: UserDefaults) -> String? {
        if let uid = defaults.string(forKey: macDeviceUIDDefaultsKey) {
            return uid
        }
        guard let stored = defaults.string(forKey: selectedDeviceUIDDefaultsKey),
              DictationMicrophonePolicy(storedValue: stored) == nil else {
            return nil
        }
        return stored
    }
}
