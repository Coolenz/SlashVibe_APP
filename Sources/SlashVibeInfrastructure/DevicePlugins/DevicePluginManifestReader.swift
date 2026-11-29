import Foundation
import SlashVibeDomain

/// Plugin manifest scan: iterates the subdirectories of the plugin discovery directory and parses `manifest.json` directory by directory.
/// JSON fields are read with JSONSerialization rather than Codable -- missing field, type mismatch and invalid value are
/// three failures that must be mapped to different DevicePluginManifestError cases, for per-plugin reporting.
public struct DevicePluginManifestReader: DevicePluginManifestSource {
    private let pluginsDirectory: URL

    public init(pluginsDirectory: URL? = nil) {
        self.pluginsDirectory = pluginsDirectory ?? DevicePluginPaths.pluginsDirectoryURL()
    }

    public func manifests() async -> [DevicePluginScanOutcome] {
        // A missing directory = no plugins installed, a normal empty state (port contract); the directory is not created and no error is reported.
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: pluginsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { Self.outcome(for: $0) }
    }

    /// Single-directory parsing: shared by scanning and asset package import (package validation evaluates the same directory shape).
    public static func outcome(for directory: URL) -> DevicePluginScanOutcome {
        let directoryName = directory.lastPathComponent
        let manifestURL = directory.appendingPathComponent("manifest.json", isDirectory: false)
        guard let data = try? Data(contentsOf: manifestURL) else {
            if !FileManager.default.fileExists(atPath: manifestURL.path) {
                return .failed(directoryName: directoryName, error: .manifestMissing)
            }
            return .failed(directoryName: directoryName, error: .manifestUnreadable("manifest.json is not readable"))
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failed(directoryName: directoryName, error: .manifestUnreadable("manifest.json is not a JSON object"))
        }
        // Required fields are all required non-empty strings: missing or type mismatch is uniformly missingField, and invalid values are reported by the
        // construction validation of DevicePluginManifest / DevicePluginConfigField as invalidField.
        guard let rawID = Self.requiredString("id", in: object) else {
            return .failed(directoryName: directoryName, error: .missingField("id"))
        }
        guard let rawDisplayName = Self.requiredString("displayName", in: object) else {
            return .failed(directoryName: directoryName, error: .missingField("displayName"))
        }
        guard let rawEntry = Self.requiredString("entry", in: object) else {
            return .failed(directoryName: directoryName, error: .missingField("entry"))
        }
        guard let rawVersion = Self.requiredString("version", in: object) else {
            return .failed(directoryName: directoryName, error: .missingField("version"))
        }
        // kind defaults to device plugin; if present it must be a recognized non-empty string -- an unrecognized kind cannot be launched as a device plugin.
        var kind = PluginKind.device
        if let rawKind = object["kind"] {
            guard let name = rawKind as? String, !name.isEmpty else {
                return .failed(directoryName: directoryName, error: .invalidField(field: "kind", reason: "must be a non-empty string when present"))
            }
            guard let parsed = PluginKind(rawValue: name) else {
                return .failed(directoryName: directoryName, error: .invalidField(field: "kind", reason: "unknown plugin kind \(name)"))
            }
            kind = parsed
        }
        let config: [DevicePluginConfigField]
        switch parseConfig(object) {
        case .failure(let error):
            return .failed(directoryName: directoryName, error: error)
        case .success(let fields):
            config = fields
        }
        // Optional metadata: if present it must be a non-empty string (author/description).
        var author: String?
        var pluginDescription: String?
        for field in ["author", "description"] {
            guard let raw = object[field] else { continue }
            guard let value = raw as? String, !value.isEmpty else {
                return .failed(directoryName: directoryName, error: .invalidField(field: field, reason: "must be a non-empty string when present"))
            }
            switch field {
            case "author": author = value
            default: pluginDescription = value
            }
        }
        let engine: DevicePluginEngineRequirement?
        switch parseEngine(object) {
        case .failure(let error):
            return .failed(directoryName: directoryName, error: error)
        case .success(let parsed):
            engine = parsed
        }
        let page: DevicePluginPage?
        switch parsePage(object) {
        case .failure(let error):
            return .failed(directoryName: directoryName, error: error)
        case .success(let parsed):
            page = parsed
        }
        do {
            let manifest = try DevicePluginManifest(
                id: rawID, kind: kind, displayName: rawDisplayName, entry: rawEntry, config: config,
                version: rawVersion, author: author, pluginDescription: pluginDescription, engine: engine,
                page: page)
            return .loaded(DiscoveredDevicePlugin(manifest: manifest, directory: directory))
        } catch {
            return .failed(directoryName: directoryName, error: error)
        }
    }

    private static func requiredString(_ key: String, in object: [String: Any]) -> String? {
        (object[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// page declaration: an object with required `title`, `entry` and optional `icon`; value validation is in DevicePluginPage.
    private static func parsePage(_ object: [String: Any]) -> Result<DevicePluginPage?, DevicePluginManifestError> {
        guard let raw = object["page"] else { return .success(nil) }
        guard let item = raw as? [String: Any] else {
            return .failure(.invalidField(field: "page", reason: "must be an object with title, entry and optional icon"))
        }
        guard let title = Self.requiredString("title", in: item) else { return .failure(.missingField("page.title")) }
        guard let entry = Self.requiredString("entry", in: item) else { return .failure(.missingField("page.entry")) }
        var icon: String?
        if let rawIcon = item["icon"] {
            guard let value = rawIcon as? String, !value.isEmpty else {
                return .failure(.invalidField(field: "page.icon", reason: "must be a non-empty string when present"))
            }
            icon = value
        }
        do {
            return .success(try DevicePluginPage(title: title, entry: entry, icon: icon))
        } catch {
            return .failure(error)
        }
    }

    /// engine declaration: an object with required `type` (closed set node/python) and optional `version`
    /// (a dotted numeric string); field-level failures map to invalidField, going through the same per-plugin elimination as config.
    private static func parseEngine(
        _ object: [String: Any]
    ) -> Result<DevicePluginEngineRequirement?, DevicePluginManifestError> {
        guard let rawEngine = object["engine"] else { return .success(nil) }
        guard let item = rawEngine as? [String: Any] else {
            return .failure(.invalidField(field: "engine", reason: "must be an object with type and optional version"))
        }
        guard let typeName = Self.requiredString("type", in: item) else {
            return .failure(.missingField("engine.type"))
        }
        guard let kind = DevicePluginEngineKind(rawValue: typeName) else {
            return .failure(.invalidField(field: "engine.type", reason: "unknown engine type \(typeName)"))
        }
        var minimumVersion: String?
        if let rawVersion = item["version"] {
            guard let value = rawVersion as? String, !value.isEmpty else {
                return .failure(.invalidField(field: "engine.version", reason: "must be a non-empty string when present"))
            }
            minimumVersion = value
        }
        return .success(DevicePluginEngineRequirement(kind: kind, minimumVersion: minimumVersion))
    }

    /// A missing config array = no configuration surface; one item failing fails the whole plugin (the error carries the `config[i].…` field path).
    private static func parseConfig(
        _ object: [String: Any]
    ) -> Result<[DevicePluginConfigField], DevicePluginManifestError> {
        guard let rawConfig = object["config"] else { return .success([]) }
        guard let items = rawConfig as? [[String: Any]] else {
            return .failure(.manifestUnreadable("config must be an array of objects"))
        }
        var fields: [DevicePluginConfigField] = []
        for (index, item) in items.enumerated() {
            guard let key = Self.requiredString("key", in: item) else {
                return .failure(.missingField("config[\(index)].key"))
            }
            guard let title = Self.requiredString("title", in: item) else {
                return .failure(.missingField("config[\(index)].title"))
            }
            guard let typeName = Self.requiredString("type", in: item) else {
                return .failure(.missingField("config[\(index)].type"))
            }
            let kind: DevicePluginConfigField.Kind
            switch typeName {
            case "string": kind = .string
            case "secret": kind = .secret
            case "number": kind = .number
            case "boolean": kind = .boolean
            case "choice":
                // The [String] bridge checks type per element: a non-string element rejects the whole, without loosening the schema.
                guard let options = item["options"] as? [String], !options.isEmpty else {
                    return .failure(.missingField("config[\(index)].options"))
                }
                kind = .choice(options)
            default:
                return .failure(.invalidField(field: "config[\(index)].type", reason: "unknown type \(typeName)"))
            }
            var defaultValue: DevicePluginConfigValue?
            if let rawDefault = item["defaultValue"] {
                // The NSNumber bridge of JSONSerialization has cross-tolerance between 0/1 and true/false,
                // which only affects how strict the type check of defaultValue is; the hosted store file uses strict Codable type checks.
                let parsed: DevicePluginConfigValue?
                switch kind {
                case .string, .secret, .choice:
                    parsed = (rawDefault as? String).map(DevicePluginConfigValue.string)
                case .number:
                    parsed = (rawDefault as? Double).map(DevicePluginConfigValue.number)
                case .boolean:
                    parsed = (rawDefault as? Bool).map(DevicePluginConfigValue.boolean)
                }
                guard let parsed else {
                    return .failure(.invalidField(field: "config[\(index)].defaultValue", reason: "must match the field type"))
                }
                defaultValue = parsed
            }
            do {
                fields.append(try DevicePluginConfigField(
                    key: key, title: title, kind: kind, defaultValue: defaultValue))
            } catch {
                return .failure(error)
            }
        }
        return .success(fields)
    }
}
