import Foundation

/// Launch-time engine resolution conclusion: resolved carries the engine executable path used for spawn; failed carries
/// a structured diagnosis (the App layer maps it to user-visible copy and repair guidance).
public enum DevicePluginEngineResolution: Sendable, Equatable {
    case resolved(executablePath: String)
    case failed(DevicePluginEngineIssue)
}

/// Structured reason an engine is not ready: carries facts only, user copy belongs to the host App layer.
public enum DevicePluginEngineIssue: Sendable, Equatable {
    case notFound(requirement: DevicePluginEngineRequirement)
    case versionUnmet(requirement: DevicePluginEngineRequirement, foundVersion: String)
}

/// Launch command: in engine mode the executable is the engine and arguments carry the plugin entry; in self-contained mode
/// the executable is the plugin entry itself, with no arguments.
public struct DevicePluginLaunchCommand: Sendable, Equatable {
    public let executableURL: URL
    public let arguments: [String]

    public init(executableURL: URL, arguments: [String] = []) {
        self.executableURL = executableURL
        self.arguments = arguments
    }

    /// The plugin's launch command: when an engine is resolved the engine runs the entry, otherwise the entry itself is the executable.
    /// `absoluteEntry`: pass the absolute path of the entry to the engine (when the working directory is not the plugin directory, e.g. recognition plugins),
    /// otherwise pass the relative path from the manifest (device plugins use the plugin directory as working directory).
    public init(plugin: DiscoveredDevicePlugin, enginePath: String?, absoluteEntry: Bool) {
        let entryURL = plugin.directory.appendingPathComponent(plugin.manifest.entry, isDirectory: false)
        if let enginePath {
            self.init(executableURL: URL(fileURLWithPath: enginePath),
                      arguments: [absoluteEntry ? entryURL.path : plugin.manifest.entry])
        } else {
            self.init(executableURL: entryURL)
        }
    }
}

/// Engine resolution port (BYOR): candidate order is user-configurable path → harvested login PATH →
/// common install directories; version probing has a timeout. pathEnvironment is for plugin subprocess injection -- the PATH
/// inherited by GUI apps does not contain user-installed locations such as Homebrew, and plugin-bundled script dependencies are filled in this way.
public protocol DevicePluginEngineResolverPort: Sendable {
    /// Resolves and probes the version per declaration; returns a structured issue when not found or the version is not satisfied.
    func resolve(_ requirement: DevicePluginEngineRequirement) async -> DevicePluginEngineResolution
    /// PATH value for plugin process injection (login shell harvest result; on failure falls back to the host PATH).
    func pathEnvironment() async -> String
}
