import Foundation

/// Host → plugin microphone subscription notices (Domain shape). Plugin integration sees only this shape;
/// the wire (PluginLink JSON op) mapping is at the Infrastructure boundary. The subscription surface is fully idempotent
/// (plugin-link-v1 "Audio channel"): a repeated subscription resends the ack, and only an involuntary termination sends stopped.
public enum DeviceMicNotice: Equatable, Sendable {
    /// Echo that the subscription is established: a fixed format and the subscribed source, with no parameter negotiation.
    case subscribed(format: DeviceMicAudioFormat, origin: DeviceMicOrigin)
    /// Subscription denied: the host has no microphone authorization, or the subscribed source is unavailable. The connection stays, and the plugin may retry on its own.
    case denied(DeviceMicReason)
    /// Involuntary termination: the subscribed source became invalid, or capture was interrupted by an audio configuration change. A subscriber's voluntary unsubscribe does not produce this notice.
    case stopped(DeviceMicReason)
}

/// Audio format echoed by `micSubscribed`. The fields exist on the wire; a format change is a protocol increment.
public struct DeviceMicAudioFormat: Equatable, Sendable {
    public let sampleRate: Int
    public let channels: Int
    public let encoding: String

    public init(sampleRate: Int, channels: Int, encoding: String) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.encoding = encoding
    }

    /// Current value: the same source as the official dictation consumption format inside the host (a 32 kHz upstream downsampling product).
    public static let linear16Mono16k = DeviceMicAudioFormat(
        sampleRate: 16_000,
        channels: 1,
        encoding: "linear16")
}
