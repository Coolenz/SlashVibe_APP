import Foundation

/// Display surface forwarding port: the device-side exit of the pixel frame channel (plugin-link-v1 "Device channel and boundaries").
/// The device session lifecycle is aligned with the plugin display session: activate after the displayStart ruling passes,
/// deactivate on terminal states (stop/disconnect/host exit/re-authorization rejected).
public protocol DevicePluginDisplaySinkPort: Sendable {
    /// Opens the device session: on success returns the effective frame parameters; returns deviceUnavailable when the device is not in the loop, in maintenance, or
    /// the device has not switched display.
    func activate(fps: Int) async -> DevicePluginDisplayActivation
    /// Releases the device session; idempotent when not open. In-flight frames are written out best-effort, and no new frames are accepted.
    func deactivate() async
    /// The frame has passed structure validation; latest-wins admission (1 frame in flight + 1 latest candidate) is the
    /// port implementer's responsibility -- only it knows when the device write completes; the submitter sends only the latest frame.
    /// Payload content does not go into logs.
    func submitFrame(jpeg: Data, from pluginID: String) async
}

/// Result of opening the device session. fps is the tier the host allows: the device does not negotiate frame rate, and frames beyond the tier are dropped by the port implementer.
public enum DevicePluginDisplayActivation: Equatable, Sendable {
    case active(fps: Int, parameters: DevicePluginDisplayParameters)
    case deviceUnavailable
}
