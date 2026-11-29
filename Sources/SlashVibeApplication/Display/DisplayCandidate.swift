import Foundation

/// Plugins that can appear in the KEY4 switching cycle: plugins whose enablement state is enabled, sorted by display name.
public struct DisplayCandidate: Sendable, Equatable {
    public let pluginID: String
    public let displayName: String

    public init(pluginID: String, displayName: String) {
        self.pluginID = pluginID
        self.displayName = displayName
    }
}
