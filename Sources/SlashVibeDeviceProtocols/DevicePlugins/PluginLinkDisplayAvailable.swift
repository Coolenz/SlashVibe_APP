import Foundation

/// Wire payload of `displayAvailable` (host → plugin): a control message with no business fields,
/// and only the `op` field on the wire (same as the four empty-payload messages in plugin-link-v1 "Lifecycle messages").
/// For semantics see "Pixel frame channel › Activation and lifecycle": the display surface has just become available to this plugin,
/// and the plugin may immediately (re)`displayStart`.
public struct PluginLinkDisplayAvailable: Equatable, Sendable, Codable {
    public init() {}
}
