import Foundation
import SlashVibeDomain

/// Display surface of the simulated device: when the simulated device takes over the device services, this is the endpoint display surface behind the device slot.
/// Activation always succeeds; frames land on no hardware — the simulated device window shows the device slot's content via the display service's preview frame stream.
/// Activation and release correspond to a real device switching display mode via `display.mode.set`: the device enters and leaves streaming accordingly, and where input goes changes with it.
public actor SimulatedDeviceDisplaySink: DevicePluginDisplaySinkPort {
    private let displayModeChanged: @Sendable (Bool) async -> Void
    private var isStreaming = false

    /// - Parameter displayModeChanged: Called when the device enters or leaves streaming; the parameter is true when entering streaming; called only when the display mode
    ///   actually changes.
    public init(displayModeChanged: @escaping @Sendable (Bool) async -> Void) {
        self.displayModeChanged = displayModeChanged
    }

    public func activate(fps: Int) async -> DevicePluginDisplayActivation {
        guard !isStreaming else { return .active(fps: fps, parameters: .current) }
        isStreaming = true
        await displayModeChanged(true)
        return .active(fps: fps, parameters: .current)
    }

    public func deactivate() async {
        guard isStreaming else { return }
        isStreaming = false
        await displayModeChanged(false)
    }

    public func submitFrame(jpeg: Data, from pluginID: String) async {}
}
