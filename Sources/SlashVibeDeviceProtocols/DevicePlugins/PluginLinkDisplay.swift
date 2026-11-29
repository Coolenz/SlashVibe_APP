import Foundation
import SlashVibeDomain

/// Wire payloads of the display surface lifecycle ops (plugin-link-v1 "Message catalog"). reason
/// uses the Domain enum directly — the rawValue is the wire string, visible to both sides.
/// displayStartDenied is a business denial: the connection stays and does not go through the error op.
public struct PluginLinkDisplayStart: Equatable, Sendable, Codable {
    public let fps: Int?

    public init(fps: Int?) {
        self.fps = fps
    }
}

public struct PluginLinkDisplayStartDenied: Equatable, Sendable, Codable {
    public let reason: DevicePluginDisplayStartDeniedReason

    public init(reason: DevicePluginDisplayStartDeniedReason) {
        self.reason = reason
    }
}

public struct PluginLinkDisplayStarted: Equatable, Sendable, Codable {
    public let width: Int
    public let height: Int
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let format: String
    public let maxFrameBytes: Int
    /// Session tier the host echoes with the grant (current value = requested tier or the default 30).
    public let fps: Int

    public init(
        width: Int,
        height: Int,
        logicalWidth: Int,
        logicalHeight: Int,
        format: String,
        maxFrameBytes: Int,
        fps: Int
    ) {
        self.width = width
        self.height = height
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.format = format
        self.maxFrameBytes = maxFrameBytes
        self.fps = fps
    }
}

public struct PluginLinkDisplayStop: Equatable, Sendable, Codable {
    public init() {}
}

public struct PluginLinkDisplayStopped: Equatable, Sendable, Codable {
    public let reason: DevicePluginDisplayStoppedReason

    public init(reason: DevicePluginDisplayStoppedReason) {
        self.reason = reason
    }
}

public struct PluginLinkDisplayFrameRejected: Equatable, Sendable, Codable {
    public let reason: DevicePluginFrameRejectionReason

    public init(reason: DevicePluginFrameRejectionReason) {
        self.reason = reason
    }
}
