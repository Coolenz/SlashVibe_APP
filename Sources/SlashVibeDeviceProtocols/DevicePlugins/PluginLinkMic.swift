import Foundation
import SlashVibeDomain

/// Wire payloads of the microphone subscription lifecycle ops (plugin-link-v1 "Audio channel"). The subscription surface
/// is fully idempotent: a repeated `micSubscribe` resends the ack, `micUnsubscribe` without a subscription is a no-op, and it does not copy
/// the display surface's timing-based disconnects.
public struct PluginLinkMicSubscribe: Equatable, Sendable, Codable {
    public let source: DeviceMicOrigin

    public init(source: DeviceMicOrigin) {
        self.source = source
    }
}

public struct PluginLinkMicUnsubscribe: Equatable, Sendable, Codable {
    public init() {}
}

public struct PluginLinkMicSubscribed: Equatable, Sendable, Codable {
    public let sampleRate: Int
    public let channels: Int
    public let encoding: String
    public let source: DeviceMicOrigin

    public init(format: DeviceMicAudioFormat, source: DeviceMicOrigin) {
        self.sampleRate = format.sampleRate
        self.channels = format.channels
        self.encoding = format.encoding
        self.source = source
    }

    public var format: DeviceMicAudioFormat {
        DeviceMicAudioFormat(sampleRate: sampleRate, channels: channels, encoding: encoding)
    }
}

/// Subscription denied: the connection stays and the plugin may retry on its own.
public struct PluginLinkMicSubscribeDenied: Equatable, Sendable, Codable {
    public let reason: DeviceMicReason

    public init(reason: DeviceMicReason) {
        self.reason = reason
    }
}

/// Fact of an involuntary termination: a subscriber's voluntary unsubscribe does not produce this op.
public struct PluginLinkMicStopped: Equatable, Sendable, Codable {
    public let reason: DeviceMicReason

    public init(reason: DeviceMicReason) {
        self.reason = reason
    }
}
