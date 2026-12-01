import Foundation
import CoreAudio
import Testing
@testable import SlashVibeApp
import SlashVibeDomain
import SlashVibeInfrastructure

@Suite
@MainActor
struct AudioInputSettingsStoreTests {
    /// A missing key and a value that names neither a policy nor a present device both end as the automatic policy with the Mac's
    /// default input: a nonexistent input source is not left in the capture route (docs/adr/0013-dictation-microphone-policy.md).
    @Test(arguments: [nil, "__removed_option__"] as [String?])
    func absentOrUnknownStoredSelectionEndsAsAutomaticWithTheDefaultInput(storedValue: String?) {
        let ephemeral = makeEphemeralDefaults("AudioInputSettingsStoreTests")
        defer { ephemeral.cleanup() }
        if let storedValue {
            ephemeral.defaults.set(storedValue, forKey: AudioInputSettingsStore.selectedDeviceUIDDefaultsKey)
        }

        let store = AudioInputSettingsStore(defaults: ephemeral.defaults)

        #expect(store.microphonePolicy == .automatic)
        #expect(store.macMicrophoneDeviceUID == nil)
        #expect(AudioInputSettingsStore.preferredDeviceUID(from: ephemeral.defaults) == nil)
    }

    /// The input selection of an earlier version was one value: a Mac device's identifier meant that device for the Mac microphone, and
    /// the device key followed the trigger. On first read it is moved to its own key, and the policy key names the policy.
    @Test
    func legacyDeviceIdentifierMovesToTheMacMicrophoneDevice() {
        let ephemeral = makeEphemeralDefaults("AudioInputSettingsStoreTests")
        defer { ephemeral.cleanup() }
        let device = macDevice(uid: "legacy-uid")
        ephemeral.defaults.set("legacy-uid", forKey: AudioInputSettingsStore.selectedDeviceUIDDefaultsKey)

        // Before the store runs, a reader of the defaults still finds the device under the policy key.
        #expect(AudioInputSettingsStore.preferredDeviceUID(from: ephemeral.defaults) == "legacy-uid")

        let store = AudioInputSettingsStore(defaults: ephemeral.defaults, availableDevicesProvider: { [device] })

        #expect(store.microphonePolicy == .automatic)
        #expect(store.macMicrophoneDeviceUID == "legacy-uid")
        #expect(ephemeral.defaults.string(forKey: AudioInputSettingsStore.selectedDeviceUIDDefaultsKey) == DictationMicrophonePolicy.automatic.rawValue)
        #expect(ephemeral.defaults.string(forKey: AudioInputSettingsStore.macDeviceUIDDefaultsKey) == "legacy-uid")
    }

    /// A Mac device that is unplugged is cleared from the Mac microphone on the next device refresh, and the default input is used.
    @Test
    func unpluggedMacDeviceIsClearedOnRefresh() {
        let ephemeral = makeEphemeralDefaults("AudioInputSettingsStoreTests")
        defer { ephemeral.cleanup() }
        let store = AudioInputSettingsStore(
            defaults: ephemeral.defaults,
            availableDevicesProvider: { [] })

        store.selectMacMicrophoneDevice(uid: "gone-uid")
        #expect(AudioInputSettingsStore.preferredDeviceUID(from: ephemeral.defaults) == "gone-uid")

        store.refreshAvailableDevices()

        #expect(store.macMicrophoneDeviceUID == nil)
        #expect(AudioInputSettingsStore.preferredDeviceUID(from: ephemeral.defaults) == nil)
    }

    /// The device policy is stored as a policy and never as the device's USB identifier: CoreAudio changing that identifier
    /// (a replug, a different USB port) leaves the selection as it is.
    @Test
    func devicePolicySurvivesUSBIdentifierChanges() {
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

        store.setMicrophonePolicy(.preferDevice)
        store.refreshAvailableDevices()

        #expect(store.microphonePolicy == .preferDevice)
        #expect(store.slashVibeUACDevice?.uid == "new-uac-uid")
        #expect(AudioInputSettingsStore.preferredDeviceUID(from: ephemeral.defaults) == nil)
        #expect(AudioInputSettingsStore.microphonePolicy(from: ephemeral.defaults) == .preferDevice)
    }

    private func macDevice(uid: String) -> SlashVibeUACAudioDeviceDescriptor {
        SlashVibeUACAudioDeviceDescriptor(
            uid: uid,
            name: "External Microphone",
            manufacturer: "Example",
            transportType: kAudioDeviceTransportTypeUSB,
            modelUID: "Example-Mic",
            vendorID: 0x1234,
            productID: 0x5678
        )
    }
}
