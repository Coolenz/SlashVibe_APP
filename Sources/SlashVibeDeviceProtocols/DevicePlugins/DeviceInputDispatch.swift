import Foundation

/// Where device input events go, the same rule in both display modes (wire.md, "Address 1 input and Session",
/// plugin-link-v1, "Input event channel"): during the dashboard page, key edges and the joystick go to the host inbound events; during streaming, they go to
/// the holder of the plugin display session instead, and other events are dropped. KEY4 is the host's display source switch key and goes only to host inbound events in both modes.
/// The real-device runtime and the simulated device share this rule; the event number and input generation handed to the plugin are also allocated here.
public struct DeviceInputDispatch: Sendable {
    public enum Route: Sendable {
        case host(ScreenInboundEvent)
        case plugin(DevicePluginDisplayInputEvent)
    }

    /// Input generation: incremented when the display mode switches or the input state is invalidated.
    public private(set) var generation: UInt32 = 0
    private var nextEventID: UInt32 = 0

    public init() {}

    /// `streaming` true means the device is currently showing the plugin picture. Returning nil means drop.
    public mutating func dispatch(_ event: ScreenInboundEvent, streaming: Bool) -> Route? {
        if case .sourceSwitchRequested = event { return .host(event) }
        guard streaming else { return .host(event) }
        guard let plugin = pluginEvent(for: event) else { return nil }
        return .plugin(plugin)
    }

    /// The display mode switches between streaming and other modes: the input destination changes, and the state on both sides is no longer continuous. On entering streaming,
    /// a reset is sent to the plugin; in both directions the host's input state is invalidated.
    public mutating func displayModeChanged(enteringStreaming: Bool)
        -> (plugin: DevicePluginDisplayInputEvent?, host: ScreenInboundEvent)
    {
        (enteringStreaming ? reset() : nil, .inputStateInvalidated)
    }

    /// Input invalidation becomes a reset; inbound events that cannot be handed to the plugin return nil and do not consume an event number
    /// -- event numbers belong only to input the plugin actually receives.
    private mutating func pluginEvent(for inbound: ScreenInboundEvent) -> DevicePluginDisplayInputEvent? {
        if case .inputStateInvalidated = inbound { return reset() }
        let next = nextEventID &+ 1
        guard let event = DevicePluginDisplayInputEvent(
            inboundEvent: inbound, eventID: next, inputGeneration: generation) else { return nil }
        nextEventID = next
        return event
    }

    private mutating func reset() -> DevicePluginDisplayInputEvent {
        generation &+= 1
        nextEventID &+= 1
        return DevicePluginDisplayInputEvent(
            kind: .reset,
            eventID: nextEventID,
            sampledMilliseconds: 0,
            element: 0,
            value: 0,
            inputGeneration: generation)
    }
}
