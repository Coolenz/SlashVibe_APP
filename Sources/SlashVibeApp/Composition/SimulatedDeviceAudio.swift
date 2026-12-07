import Foundation
import SlashVibeDomain
import SlashVibeInfrastructure

/// The simulated device's microphone and speaker: the input and output devices the user selected in the simulated device window; both are unavailable if none is selected.
/// The plugin's deviceMic and speaker PCM, dictation's Screen voice key, and the window's cue sounds all go in and out through these two sockets.
/// To the host they are different devices from the system default input and output: so they neither follow the default device nor fall back.
struct SimulatedDeviceAudio {
    let speaker: any DevicePluginSpeakerSinkPort

    init() {
        speaker = UACSpeakerOutput(
            deviceProvider: {
                guard let uid = Self.selectedDevice(AppPreferenceKeys.DeviceWindow.speakerUID) else { return nil }
                return SlashVibeUACDeviceCatalog.availableOutputDevices().first { $0.uid == uid }
            },
            volumeProvider: { SpeakerVolume.gain(from: AppPreferenceStore.current) })
    }

    /// Open one more device microphone path. Plugin dispatch and dictation each open the selected input device, which, like the real device's two UAC captures,
    /// do not disturb each other; `outputSampleRateProvider` gives this path's output sample rate.
    func makeMicrophone(outputSampleRateProvider: @escaping @Sendable () -> Int) -> SystemMicCaptureSource {
        SystemMicCaptureSource(
            preferredDeviceUIDProvider: { Self.selectedDevice(AppPreferenceKeys.DeviceWindow.microphoneUID) },
            requiresSelectedDevice: true,
            targetSampleRateProvider: outputSampleRateProvider)
    }

    /// Whether the selected input device is still present.
    var isMicrophoneAvailable: Bool {
        guard let uid = Self.selectedDevice(AppPreferenceKeys.DeviceWindow.microphoneUID) else { return false }
        return AudioInputDeviceCatalog.deviceID(forUID: uid) != nil
    }

    /// UID of the selected device; nil if none has been selected.
    private static func selectedDevice(_ key: String) -> String? {
        guard let uid = AppPreferenceStore.current.string(forKey: key), !uid.isEmpty else { return nil }
        return uid
    }
}
