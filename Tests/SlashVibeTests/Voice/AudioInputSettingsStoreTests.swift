import Foundation
import CoreAudio
import Testing
@testable import SlashVibeApp
import SlashVibeInfrastructure

@Suite
@MainActor
struct AudioInputSettingsStoreTests {
    /// A missing key and a delisted value both return to the system default: a nonexistent input source is not left in the capture route, and it does not count as automatic selection.
    @Test(arguments: [nil, "__removed_option__"] as [String?])
    func absentOrUnknownStoredSelectionFallsBackToSystemDefault(storedValue: String?) {
        let ephemeral = makeEphemeralDefaults("AudioInputSettingsStoreTests")
        defer { ephemeral.cleanup() }
        if let storedValue {
            ephemeral.defaults.set(storedValue, forKey: AudioInputSettingsStore.selectedDeviceUIDDefaultsKey)
        }

        let store = AudioInputSettingsStore(defaults: ephemeral.defaults)

        #expect(store.selectedSelectionID == AudioInputSettingsStore.systemDefaultSelectionID)
        #expect(AudioInputSettingsStore.preferredDeviceUID(from: ephemeral.defaults) == nil)
        #expect(!AudioInputSettingsStore.isAutomaticSelection(from: ephemeral.defaults))
    }

    /// Automatic selection only recognizes an explicitly stored automaticSelectionID: a missing key and any concrete device selection do not count as automatic.
    @Test(arguments: [
        (nil, false),
        (AudioInputSettingsStore.automaticSelectionID, true),
        (AudioInputSettingsStore.systemDefaultSelectionID, false),
        (AudioInputSettingsStore.slashVibeUACSelectionID, false),
        ("audio-device-uid", false),
    ] as [(String?, Bool)])
    func automaticSelectionRequiresExplicitChoice(storedValue: String?, expected: Bool) {
        let ephemeral = makeEphemeralDefaults("AudioInputSettingsStoreTests")
        defer { ephemeral.cleanup() }
        if let storedValue {
            ephemeral.defaults.set(storedValue, forKey: AudioInputSettingsStore.selectedDeviceUIDDefaultsKey)
        }
        #expect(AudioInputSettingsStore.isAutomaticSelection(from: ephemeral.defaults) == expected)
    }

    @Test
    func semanticUACSelectionSurvivesCoreAudioUIDChanges() {
        let ephemeral = makeEphemeralDefaults("AudioInputSettingsStoreTests")
        defer { ephemeral.cleanup() }

        let device = SlashVibeUACAudioDeviceDescriptor(
            uid: "new-uac-uid",
            name: "SlashVibe Microphone",
            manufacturer: "SlashVibe",
            transportType: kAudioDeviceTransportTypeUSB,
            modelUID: "SlashVibe-UAC2",
            vendorID: SlashVibeUACDeviceCatalog.slashVibeVendorID,
            productID: SlashVibeUACDeviceCatalog.slashVibeScreenProductID
        )
        let store = AudioInputSettingsStore(
            defaults: ephemeral.defaults,
            availableDevicesProvider: { [device] }
        )

        store.selectSlashVibeUAC()
        store.refreshAvailableDevices()

        #expect(store.selectedSelectionID == AudioInputSettingsStore.slashVibeUACSelectionID)
        #expect(store.slashVibeUACDevice?.uid == "new-uac-uid")
    }
}
