import Foundation

/// Script runtime engine declared by the plugin (BYOR: the engine is a fact of the user's machine; the host only resolves and probes,
/// and does not distribute or maintain). kind is a closed set, extended with the resolver's support surface.
public enum DevicePluginEngineKind: String, Sendable, Equatable {
    case node
    case python
}

public struct DevicePluginEngineRequirement: Sendable, Hashable {
    public let kind: DevicePluginEngineKind
    public let minimumVersion: String?

    public init(kind: DevicePluginEngineKind, minimumVersion: String? = nil) {
        self.kind = kind
        self.minimumVersion = minimumVersion
    }

    /// Whether the installed version satisfies the declaration: always satisfied when nothing is declared. Comparison goes segment by segment over dot-separated numbers, missing segments padded with zero,
    /// and a higher leading segment satisfies immediately (22.11 satisfies "22" and also "22.4").
    /// Either side unparseable is treated as not satisfied -- when factual data is incomplete, take the stricter side.
    public func isSatisfied(byInstalledVersion installed: String) -> Bool {
        guard let declared = minimumVersion, let required = Self.numericComponents(declared) else { return true }
        guard let found = Self.leadingVersionComponents(in: installed) else { return false }
        let count = max(required.count, found.count)
        for index in 0..<count {
            let wanted = index < required.count ? required[index] : 0
            let actual = index < found.count ? found[index] : 0
            if actual > wanted { return true }
            if actual < wanted { return false }
        }
        return true
    }

    /// Whole-string parse of dot-separated numbers ("22", "22.4.1"); a prefix, suffix or empty segment returns nil,
    /// for whole-string validation on the manifest declaration side.
    static func numericComponents(_ version: String) -> [Int]? {
        let segments = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return nil }
        var components: [Int] = []
        for segment in segments {
            guard let value = Int(segment), "\(value)" == segment else { return nil }
            components.append(value)
        }
        return components
    }

    /// First dot-separated number run in version probe output (skipping prefixes like "v" or names): `v22.11.0-extra`,
    /// `Python 3.12.1` both take the digit sequence.
    static func leadingVersionComponents(in text: String) -> [Int]? {
        guard let match = text.firstMatch(of: /\d+(?:\.\d+)*/) else { return nil }
        return numericComponents(String(match.output))
    }
}
