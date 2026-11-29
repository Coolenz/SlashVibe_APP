import Foundation

/// Third-party plugin manifest: the declarations in `manifest.json` inside the plugin directory (ADR 0007 decision 3 -- declarative
/// config surface, the schema ships statically with the manifest).
/// The directory name does not carry identity -- identity is the manifest id (ADR 0007 decision 5).
public struct DevicePluginManifest: Sendable, Equatable {
    /// Stable identity, `[A-Za-z0-9._-]`, 1…64 characters.
    public let id: String
    /// Plugin kind; defaults to `.device`.
    public let kind: PluginKind
    public let displayName: String
    /// Executable entry: relative path within the plugin directory; absolute paths and `..` segments are invalid.
    public let entry: String
    /// Declarative config items; with no config declared there is no config surface.
    public let config: [DevicePluginConfigField]
    /// Version string: one of the asset identities for the install/uninstall and upgrade surfaces; required for scanning and import alike.
    public let version: String
    public let author: String?
    public let pluginDescription: String?
    /// Script runtime engine declaration; default = the entry is a self-contained executable (compiled artifact or a script with a shebang).
    public let engine: DevicePluginEngineRequirement?
    /// In-App page declaration; default = the plugin has only the config form on the management page in the App.
    public let page: DevicePluginPage?

    public init(
        id: String,
        kind: PluginKind = .device,
        displayName: String,
        entry: String,
        config: [DevicePluginConfigField] = [],
        version: String,
        author: String? = nil,
        pluginDescription: String? = nil,
        engine: DevicePluginEngineRequirement? = nil,
        page: DevicePluginPage? = nil
    ) throws(DevicePluginManifestError) {
        guard !id.isEmpty, id.count <= 64, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }) else {
            throw .invalidField(field: "id", reason: "must be 1…64 chars of [A-Za-z0-9._-]")
        }
        guard !displayName.isEmpty else {
            throw .invalidField(field: "displayName", reason: "must not be empty")
        }
        guard !entry.isEmpty, !entry.hasPrefix("/"), !entry.hasPrefix("~"),
              !entry.split(separator: "/").contains("..") else {
            throw .invalidField(field: "entry", reason: "must be a relative path inside the plugin directory without ..")
        }
        guard !version.isEmpty, version.count <= 256 else {
            throw .invalidField(field: "version", reason: "must be 1…256 characters")
        }
        var seenKeys = Set<String>()
        for field in config {
            guard seenKeys.insert(field.key).inserted else {
                throw .invalidField(field: "config", reason: "duplicate key \(field.key)")
            }
        }
        for (field, value) in [("author", author), ("description", pluginDescription)] {
            guard let value, !value.isEmpty else { continue }
            guard value.count <= 256 else {
                throw .invalidField(field: field, reason: "must be at most 256 characters")
            }
        }
        if let engine, let minimum = engine.minimumVersion {
            guard DevicePluginEngineRequirement.numericComponents(minimum) != nil else {
                throw .invalidField(field: "engine.version", reason: "must be dotted numeric segments like 22 or 22.4")
            }
        }
        if kind == .speechRecognition {
            try Self.validateSpeechRecognition(config: config, page: page)
        }
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.entry = entry
        self.config = config
        self.version = version
        self.author = author
        self.pluginDescription = pluginDescription
        self.engine = engine
        self.page = page
    }

    /// Recognition plugins have no resident process or PluginLink, so the page has no channel to talk; the type of a reserved config item determines how it is handed to
    /// the adapter (`apiKey` must be secret: masked in the form, the value never logged).
    private static func validateSpeechRecognition(
        config: [DevicePluginConfigField],
        page: DevicePluginPage?
    ) throws(DevicePluginManifestError) {
        guard page == nil else {
            throw .invalidField(field: "page", reason: "speech-recognition plugins have no page")
        }
        for field in config {
            let expected: String
            let accepted: Bool
            switch field.key {
            case SpeechPluginConfigKey.apiKey:
                expected = "secret"
                accepted = field.kind == .secret
            case SpeechPluginConfigKey.model:
                expected = "string or choice"
                if case .choice = field.kind { accepted = true } else { accepted = field.kind == .string }
            case SpeechPluginConfigKey.endpoint:
                expected = "string"
                accepted = field.kind == .string
            default:
                continue
            }
            guard accepted else {
                throw .invalidField(field: "config[\(field.key)].type", reason: "reserved key \(field.key) must be \(expected)")
            }
        }
    }
}

/// manifest `page`: the plugin's page under the "Plugins" group in the App sidebar. `entry` and `icon` are paths inside the plugin directory
/// (relative, same rules as `entry`); the page is a web page bundled with the plugin, loaded by the host in an embedded web container.
public struct DevicePluginPage: Sendable, Equatable {
    public let title: String
    public let entry: String
    public let icon: String?

    public init(title: String, entry: String, icon: String? = nil) throws(DevicePluginManifestError) {
        guard !title.isEmpty, title.count <= 64 else {
            throw .invalidField(field: "page.title", reason: "must be 1…64 characters")
        }
        for (field, path) in [("page.entry", entry), ("page.icon", icon)] {
            guard let path else { continue }
            guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"),
                  !path.split(separator: "/").contains("..") else {
                throw .invalidField(field: field, reason: "must be a relative path inside the plugin directory without ..")
            }
        }
        self.title = title
        self.entry = entry
        self.icon = icon
    }
}
