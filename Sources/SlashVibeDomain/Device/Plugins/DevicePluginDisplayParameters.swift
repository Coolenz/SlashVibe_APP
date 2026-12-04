import Foundation

/// Display surface parameters (current value of `displayStarted` in plugin-link-v1 "Pixel frame channel · Activation and lifecycle"):
/// width/height are the JPEG frame size the plugin must deliver (physical orientation, after the logical image is pre-rotated),
/// logicalWidth/logicalHeight are the logical canvas in content-semantic orientation. maxFrameBytes is the upper limit of a full-screen image
/// on the device; the real-device surface and the inspection surface use the same value, so a plugin does not need to change encoding parameters when an inspection session is promoted to a real device.
public struct DevicePluginDisplayParameters: Equatable, Sendable {
    /// Host default tier: a full-frame write measures 16-36 ms (sustainable 34-39 frames/s), 30 leaves headroom for forwarding.
    public static let defaultFps = 30

    /// Protocol closed set of displayStart request values; out of range is a protocol violation (invalidMessage disconnects).
    public static let fpsClosedSet: Set<Int> = [15, 30, 45, 60]

    public static let current = DevicePluginDisplayParameters(
        width: 480,
        height: 800,
        logicalWidth: 800,
        logicalHeight: 480,
        format: "jpeg",
        maxFrameBytes: 327_680)

    public let width: Int
    public let height: Int
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let format: String
    public let maxFrameBytes: Int

    public init(
        width: Int,
        height: Int,
        logicalWidth: Int,
        logicalHeight: Int,
        format: String,
        maxFrameBytes: Int
    ) {
        self.width = width
        self.height = height
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.format = format
        self.maxFrameBytes = maxFrameBytes
    }
}
