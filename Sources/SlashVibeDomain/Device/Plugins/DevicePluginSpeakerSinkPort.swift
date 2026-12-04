import Foundation

/// Exit of the speaker channel (plugin-link-v1 "Speaker channel"): PCM from the device slot holder goes from here
/// to the device's speaker. Only the holder's PCM arrives here; the holder ruling is in the on-screen coordinator.
public protocol DevicePluginSpeakerSinkPort: Sendable {
    /// Submits a block of linear16 / 32 kHz / mono PCM of arbitrary length; the exit accumulates and plays it whole by itself.
    func submitSpeakerPCM(_ pcm: Data) async
    /// Called when the device slot session ends: discards audio not yet played and releases the output. Idempotent when not started.
    func stopSpeaker() async
}
