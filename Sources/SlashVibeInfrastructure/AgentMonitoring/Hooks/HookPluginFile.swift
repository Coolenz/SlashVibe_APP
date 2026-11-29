import Foundation

/// A file under the plugin-file form: file name within the directory + template with placeholders.
public struct HookPluginFile: Sendable, Equatable {
    public let name: String
    public let template: String

    public init(name: String, template: String) {
        self.name = name
        self.template = template
    }
}
