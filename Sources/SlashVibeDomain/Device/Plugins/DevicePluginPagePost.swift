import Foundation

/// A message the plugin sends to its own in-App page (the host does not interpret the content).
public struct DevicePluginPagePost: Sendable, Equatable {
    public let pluginID: String
    public let data: PluginValue

    public init(pluginID: String, data: PluginValue) {
        self.pluginID = pluginID
        self.data = data
    }
}
