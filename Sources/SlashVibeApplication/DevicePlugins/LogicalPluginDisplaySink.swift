import Foundation
import SlashVibeDomain

/// Logical display surface (the inspection display surface the host provides to plugins: same authorization parameters as a real device,
/// frames are only validated and previewed, not sent to a device, no input).
public actor LogicalPluginDisplaySink: DevicePluginDisplaySinkPort {
    public init() {}

    public func activate(fps: Int) async -> DevicePluginDisplayActivation {
        .active(fps: fps, parameters: .current)
    }

    public func deactivate() async {}

    public func submitFrame(jpeg: Data, from pluginID: String) async {}
}
