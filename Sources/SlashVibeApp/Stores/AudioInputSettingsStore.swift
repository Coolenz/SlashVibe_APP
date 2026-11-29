import Foundation
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

@MainActor
final class AudioInputSettingsStore: ObservableObject, @unchecked Sendable {
    nonisolated static let systemDefaultSelectionID = "__system_default__"
    nonisolated static let automaticSelectionID = "__slashvibe_automatic__"
    nonisolated static let slashVibeUACSelectionID = "__slashvibe_uac__"
    nonisolated static let selectedDeviceUIDDefaultsKey = AppPreferenceKeys.AudioInput.selectedDeviceUID

    struct AvailabilitySnapshot: Equatable {
        var availableDevices: [SlashVibeUACAudioDeviceDescriptor] = []
        var slashVibeUACDevice: SlashVibeUACAudioDeviceDescriptor?
    }

    @Published private(set) var availability = AvailabilitySnapshot()
    @Published var selectedSelectionID: String {
        didSet {
            defaults.set(selectedSelectionID, forKey: Self.selectedDeviceUIDDefaultsKey)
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
        let storedSelection = defaults.string(forKey: Self.selectedDeviceUIDDefaultsKey)
        self.selectedSelectionID = storedSelection ?? Self.systemDefaultSelectionID
        refreshAvailableDevices()
    }

    var availableDevices: [SlashVibeUACAudioDeviceDescriptor] { availability.availableDevices }
    var slashVibeUACDevice: SlashVibeUACAudioDeviceDescriptor? { availability.slashVibeUACDevice }

    var selectedDeviceUIDForCapture: String? {
        Self.preferredDeviceUID(from: defaults)
    }

    func refreshAvailableDevices() {
        let devices = availableDevicesProvider()
        let nextAvailability = AvailabilitySnapshot(
            availableDevices: devices,
            slashVibeUACDevice: SlashVibeUACDeviceCatalog.matchingSlashVibeUAC(in: devices)
        )
        if availability != nextAvailability {
            availability = nextAvailability
        }

        if selectedSelectionID != Self.automaticSelectionID,
           selectedSelectionID != Self.systemDefaultSelectionID,
           selectedSelectionID != Self.slashVibeUACSelectionID,
           !devices.contains(where: { $0.uid == selectedSelectionID }) {
            selectedSelectionID = Self.systemDefaultSelectionID
        }
    }

    func selectSystemDefault() {
        selectedSelectionID = Self.systemDefaultSelectionID
    }

    func selectAutomatic() {
        selectedSelectionID = Self.automaticSelectionID
    }

    func selectSlashVibeUAC() {
        selectedSelectionID = Self.slashVibeUACSelectionID
    }

    func selectDevice(uid: String) {
        selectedSelectionID = uid
    }

    nonisolated static func isSlashVibeUACSelected(from defaults: UserDefaults) -> Bool {
        defaults.string(forKey: selectedDeviceUIDDefaultsKey) == slashVibeUACSelectionID
    }

    nonisolated static func isAutomaticSelection(from defaults: UserDefaults) -> Bool {
        let value = defaults.string(forKey: selectedDeviceUIDDefaultsKey)
        return value == automaticSelectionID
    }

    nonisolated static func preferredDeviceUID(from defaults: UserDefaults) -> String? {
        let storedValue = defaults.string(forKey: selectedDeviceUIDDefaultsKey)
        guard let storedValue,
              storedValue != automaticSelectionID,
              storedValue != systemDefaultSelectionID,
              storedValue != slashVibeUACSelectionID
        else {
            return nil
        }
        return storedValue
    }

}
