import Foundation

/// Config form read model: manifest declaration + current effective values (defaults already merged), bundled per plugin,
/// the output surface of DevicePluginCoordinator.configInputs(). version/author/description
/// are the author's copy and are not localized. Config is persisted on every single-field change: a running plugin decides on its own whether to follow
/// (read once at launch or watch the file).
public struct DevicePluginConfigInput: Sendable, Equatable {
    public let pluginID: String
    public let displayName: String
    public let fields: [DevicePluginConfigField]
    public let values: [String: DevicePluginConfigValue]
    /// Reading the hosted config file failed: values are defaults, the original file on disk is left untouched and is rewritten only after the next
    /// write.
    public let configLoadFailed: Bool
    public let version: String
    public let author: String?
    public let pluginDescription: String?

    public init(
        pluginID: String,
        displayName: String,
        fields: [DevicePluginConfigField],
        values: [String: DevicePluginConfigValue],
        configLoadFailed: Bool = false,
        version: String,
        author: String? = nil,
        pluginDescription: String? = nil
    ) {
        self.pluginID = pluginID
        self.displayName = displayName
        self.fields = fields
        self.values = values
        self.configLoadFailed = configLoadFailed
        self.version = version
        self.author = author
        self.pluginDescription = pluginDescription
    }
}
