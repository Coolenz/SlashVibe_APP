import Foundation

/// Access point: connection parameters the host injects through environment variables when launching the plugin process (ADR 0007 decision 5 — the access point
/// is delivered by the host, with no discovery; for paths not taken see the same entry: the token goes neither in the URL nor in command-line arguments).
/// Configuration is delivered via a file: environment variables give only the path, and values do not go in environment variables (decision 4 — secrets do not travel through environment variables).
/// The environment variable names are a plugin-side contract; changes must first change the spec.
/// Contract: docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md "Access point delivery".
public struct PluginLinkAccessPoint: Equatable, Sendable {
    public static let webSocketURLEnvironmentKey = "SLASHVIBE_PLUGIN_WS_URL"
    public static let tokenEnvironmentKey = "SLASHVIBE_PLUGIN_TOKEN"
    public static let configFileEnvironmentKey = "SLASHVIBE_PLUGIN_CONFIG"
    /// App interface language (`en` / `zh-Hans`); later changes are sent down via `languageChanged`.
    public static let languageEnvironmentKey = "SLASHVIBE_PLUGIN_LANGUAGE"
    /// The plugin's private data directory (created by the host, 0700); its contents are the plugin's own business, and the host neither reads nor manages them.
    public static let dataDirectoryEnvironmentKey = "SLASHVIBE_PLUGIN_DATA"

    public let webSocketURL: String
    public let token: String
    /// Absolute path of the configuration file; the file is a JSON object whose keys are the keys declared in the manifest config.
    public let configFileURL: String
    public let language: String?
    public let dataDirectory: String?

    public init(webSocketURL: String, token: String, configFileURL: String,
                language: String? = nil, dataDirectory: String? = nil) {
        self.webSocketURL = webSocketURL
        self.token = token
        self.configFileURL = configFileURL
        self.language = language
        self.dataDirectory = dataDirectory
    }

    public var environment: [String: String] {
        var environment = Self.hostEnvironment(
            configFileURL: configFileURL, language: language, dataDirectory: dataDirectory)
        environment[Self.webSocketURLEnvironmentKey] = webSocketURL
        environment[Self.tokenEnvironmentKey] = token
        return environment
    }

    /// Host variables unrelated to the connection that all plugins receive: configuration file, interface language, data directory.
    /// Plugins that do not go through PluginLink identification get only this group injected.
    public static func hostEnvironment(
        configFileURL: String, language: String?, dataDirectory: String?
    ) -> [String: String] {
        var environment = [configFileEnvironmentKey: configFileURL]
        if let language { environment[languageEnvironmentKey] = language }
        if let dataDirectory { environment[dataDirectoryEnvironmentKey] = dataDirectory }
        return environment
    }
}
