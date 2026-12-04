import Foundation

/// A plugin's microphone subscription: the subscriber and the source it selected.
public struct DeviceMicListener: Equatable, Sendable {
    public let pluginID: String
    public let origin: DeviceMicOrigin

    public init(pluginID: String, origin: DeviceMicOrigin) {
        self.pluginID = pluginID
        self.origin = origin
    }
}
