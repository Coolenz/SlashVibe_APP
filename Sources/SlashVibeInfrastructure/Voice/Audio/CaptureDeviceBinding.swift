import AudioUnit
import CoreAudio
import Foundation

/// Input-device binding for the capture engine.
///
/// `AVAudioEngine` follows the system default input: when the default input device changes it switches the IO unit to the new default on its own,
/// so a device the host set earlier becomes invalid (AVAudioEngine.h "AVAudioEngineConfigurationChangeNotification").
/// Whether binding is needed is therefore decided from the IO unit's current device, not by recording "what was bound last time". No rebind when already on the expected device:
/// on Bluetooth HFP the HAL input occasionally yields all-zero silence and a cold rebind hits exactly that.
struct CaptureDeviceBinding: Sendable {
    /// Device the IO unit is currently connected to; nil when it cannot be read.
    var currentDeviceID: @Sendable (AudioUnit?) -> AudioDeviceID?
    /// Switch the IO unit to the given device; `uid` is used only for logging.
    var bind: @Sendable (AudioUnit?, AudioDeviceID, String) throws -> Void

    /// A nil expected device means follow the system default input: the IO unit keeps the device selected by `AVAudioEngine`.
    func align(audioUnit: AudioUnit?, to deviceID: AudioDeviceID?, uid: String) throws {
        guard let deviceID, currentDeviceID(audioUnit) != deviceID else { return }
        try bind(audioUnit, deviceID, uid)
    }

    static let live = CaptureDeviceBinding(
        currentDeviceID: readCurrentDeviceID,
        bind: bindDevice
    )

    private static func readCurrentDeviceID(_ audioUnit: AudioUnit?) -> AudioDeviceID? {
        guard let audioUnit else { return nil }
        var deviceID = AudioDeviceID(0)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            &dataSize
        )
        return status == noErr ? deviceID : nil
    }

    private static func bindDevice(
        _ audioUnit: AudioUnit?, _ deviceID: AudioDeviceID, _ uid: String
    ) throws {
        guard let audioUnit else {
            throw AudioInputResolutionError.deviceBindingFailed
        }

        var boundDeviceID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &boundDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            SlashVibeLog.log(
                "failed to bind capture device, status=\(status), uid=\(uid)",
                category: .voice,
                level: .warning
            )
            throw AudioInputResolutionError.deviceBindingFailed
        }
        SlashVibeLog.log("capture device bound uid=\(uid) deviceID=\(deviceID)", category: .voice)
    }
}
