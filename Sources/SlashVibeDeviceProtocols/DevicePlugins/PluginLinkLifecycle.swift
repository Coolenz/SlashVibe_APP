import Foundation

/// Wire payloads of the lifecycle ops (plugin-link-v1 "Lifecycle messages"). All four messages are
/// control messages with no business payload, and only the `op` field on the wire. ready and pong are
/// plugin → host; shutdown and ping are host → plugin.
public struct PluginLinkReady: Equatable, Sendable, Codable {
    public init() {}
}

public struct PluginLinkShutdown: Equatable, Sendable, Codable {
    public init() {}
}

public struct PluginLinkPing: Equatable, Sendable, Codable {
    public init() {}
}

public struct PluginLinkPong: Equatable, Sendable, Codable {
    public init() {}
}
