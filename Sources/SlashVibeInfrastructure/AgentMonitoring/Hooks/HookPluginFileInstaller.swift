import Foundation
import SlashVibeDeviceProtocols

/// Pure functions for the plugin-file form (`HookProviderConfigFormat.pluginFiles`): rendering, conflict detection, drift detection.
///
/// No file-system writes (reads/writes are performed by `HookInstaller`). Rules:
/// - Only overwrite and delete same-name files carrying the marker; a same-name file without the marker is treated as user / third-party owned,
///   and install is rejected as a whole (no partial write);
/// - drift = missing file or unequal bytes, and reinstall self-heals.
public enum HookPluginFileInstaller {

    /// Placeholders shared by all plugin templates: the relay binary and provider socket paths (substituted by the install orchestrator).
    public static let relayPathPlaceholder = "__SLASHVIBE_RELAY_PATH__"
    public static let socketPathPlaceholder = "__SLASHVIBE_SOCKET_PATH__"

    public struct RenderedFile: Sendable, Equatable {
        public let name: String
        public let contents: Data
    }

    /// A render failure can only mean the template and the placeholder table do not match (a code defect); crash directly to expose it.
    public static func render(
        files: [HookPluginFile],
        marker: String,
        substitutions: [String: String]
    ) -> [RenderedFile] {
        files.map { file in
            precondition(file.template.contains(marker), "plugin template \(file.name) lacks marker \(marker)")
            var text = file.template
            for (placeholder, value) in substitutions {
                text = text.replacingOccurrences(of: placeholder, with: value)
            }
            precondition(
                !text.contains("__SLASHVIBE_"),
                "plugin template \(file.name) has unresolved placeholders"
            )
            return RenderedFile(name: file.name, contents: Data(text.utf8))
        }
    }

    /// Files in the directory that share a name with a template but carry no marker (not overwritable).
    public static func conflicts(existing: [String: Data], marker: String) -> [String] {
        existing
            .filter { _, data in !(String(data: data, encoding: .utf8) ?? "").contains(marker) }
            .map(\.key)
            .sorted()
    }

    public struct Drift: Sendable, Equatable {
        public let missingFiles: [String]
        public let staleFiles: [String]

        public var isHealthy: Bool { missingFiles.isEmpty && staleFiles.isEmpty }
    }

    /// `existing` contains only same-name files that exist on disk.
    public static func drift(rendered: [RenderedFile], existing: [String: Data]) -> Drift {
        var missing: [String] = []
        var stale: [String] = []
        for file in rendered {
            guard let onDisk = existing[file.name] else {
                missing.append(file.name)
                continue
            }
            if onDisk != file.contents { stale.append(file.name) }
        }
        return Drift(missingFiles: missing, staleFiles: stale)
    }
}
