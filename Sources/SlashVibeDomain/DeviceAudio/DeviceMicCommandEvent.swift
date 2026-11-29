import Foundation

/// Microphone subscription control event from plugin → host (plugin-link-v1 "Audio channel"). The server
/// only forwards and does not arbitrate; the source of truth of the subscription belongs to the host admission coordinator, and idempotent semantics settle here.
public enum DeviceMicCommandEvent: Sendable, Equatable {
    case subscribeRequested(pluginID: String, origin: DeviceMicOrigin)
    case unsubscribeRequested(pluginID: String)
}
