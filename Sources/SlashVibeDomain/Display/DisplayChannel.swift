import Foundation

/// The device display surface's current channel (ADR 0008 display channel): monitor shows built-in content, plugin shows
/// the plugin display session. Which channel is shown is decided by the host: when the device slot's display session is opened the device enters streaming,
/// and when the session ends it returns to the built-in screen. The device has only one plugin display slot: which plugin is shown in the slot is decided by the host —
/// the screen-upload service has a single session holder, and what is sent into the slot is the holder's frames; there is no slot number in the host model.
/// This type is also the payload of IPC `displayChannelStates`.
public enum DisplayChannel: String, Equatable, Sendable, Codable {
    case monitor
    case plugin
}
