import Foundation

/// Fact that a subscription was terminated by the host: the subscriber and the termination reason.
public struct DeviceMicTermination: Equatable, Sendable {
    public let pluginID: String
    public let reason: DeviceMicReason

    public init(pluginID: String, reason: DeviceMicReason) {
        self.pluginID = pluginID
        self.reason = reason
    }
}
