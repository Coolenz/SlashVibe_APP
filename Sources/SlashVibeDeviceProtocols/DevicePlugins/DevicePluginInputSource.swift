import Foundation

/// Observation port for plugin input: the device's keys and joystick during streaming, already dispatched by `DeviceInputDispatch` with event number and
/// input generation assigned, handed to the holder of the plugin display session (plugin-link-v1 "input event channel").
/// Like inbound events, it is subject to the endpoint gate: only the current device endpoint's are let through.
public protocol DevicePluginInputSource: Sendable {
    var pluginInputEvents: AsyncStream<DevicePluginDisplayInputEvent> { get }
}
