import Foundation

/// The plugin violated the PluginLink protocol or sent an unusable payload: raw text for the plugin author.
public struct DevicePluginProtocolError: Sendable, Equatable {
    public let pluginID: String
    public let detail: String

    public init(pluginID: String, detail: String) {
        self.pluginID = pluginID
        self.detail = detail
    }
}
