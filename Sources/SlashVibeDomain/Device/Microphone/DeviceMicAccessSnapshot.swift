import Foundation

/// Snapshot fact of the microphone subscription service: the plugins currently subscribed and the source each selected, stably ordered by subscription time,
/// at most one entry per plugin. The snapshot expresses access only and carries no audio data — the byte stream is carried by the transport adapter layer.
public struct DeviceMicAccessSnapshot: Equatable, Sendable {
    public let listeners: [DeviceMicListener]

    public init(listeners: [DeviceMicListener]) {
        self.listeners = listeners
    }
}
