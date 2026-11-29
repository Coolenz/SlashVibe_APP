import Foundation

/// A single config item declared by a plugin (ADR 0007 decision 3 -- the schema ships statically with the manifest,
/// and the host renders it as a form in the "Plugins" section of settings). title is the plugin author's copy; the host does not localize it.
public struct DevicePluginConfigField: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case string
        /// Secret: stored and injected like string, the form uses SecureField, the value is never logged (ADR 0007 decision 4).
        case secret
        case number
        case boolean
        /// Enum string; options is non-empty, and the default falls back to the first item.
        case choice([String])
    }

    /// Config item key, `[A-Za-z0-9._-]`, 1…64 characters (same character set as the manifest id).
    public let key: String
    public let title: String
    public let kind: Kind
    /// nil → the zero value of the type (empty string for string/secret, number 0, boolean false, first item for choice).
    public let defaultValue: DevicePluginConfigValue?

    public init(
        key: String,
        title: String,
        kind: Kind,
        defaultValue: DevicePluginConfigValue? = nil
    ) throws(DevicePluginManifestError) {
        guard !key.isEmpty, key.count <= 64, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }) else {
            throw .invalidField(field: "config.key", reason: "must be 1…64 chars of [A-Za-z0-9._-]")
        }
        guard !title.isEmpty else {
            throw .invalidField(field: "config[\(key)].title", reason: "must not be empty")
        }
        if case .choice(let options) = kind, options.isEmpty {
            throw .invalidField(field: "config[\(key)].options", reason: "must not be empty")
        }
        if let defaultValue, !Self.accepts(defaultValue, for: kind) {
            throw .invalidField(field: "config[\(key)].defaultValue", reason: "must match the field kind")
        }
        self.key = key
        self.title = title
        self.kind = kind
        self.defaultValue = defaultValue
    }

    /// Default value: when defaultValue is not declared, the type's zero value is used.
    public var resolvedDefaultValue: DevicePluginConfigValue {
        switch kind {
        case .string, .secret: return defaultValue ?? .string("")
        case .number: return defaultValue ?? .number(0)
        case .boolean: return defaultValue ?? .boolean(false)
        case .choice(let options): return defaultValue ?? .string(options[0])
        }
    }

    /// The value matches the field type (choice must also be ∈ options); when a stored value in the hosted file does not match,
    /// it is rebuilt from the default value, which is the convergence rule for stored values after a manifest upgrade.
    public func accepts(_ value: DevicePluginConfigValue) -> Bool {
        Self.accepts(value, for: kind)
    }

    private static func accepts(_ value: DevicePluginConfigValue, for kind: Kind) -> Bool {
        switch (kind, value) {
        case (.string, .string), (.secret, .string), (.number, .number), (.boolean, .boolean):
            return true
        case (.choice(let options), .string(let raw)):
            return options.contains(raw)
        default:
            return false
        }
    }
}
