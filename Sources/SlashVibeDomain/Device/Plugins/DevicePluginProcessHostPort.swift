import Foundation

/// Plugin process exit event: the status code is Process.terminationStatus (including exits caused by terminate).
/// `pid` is the exiting process's own pid -- a process may exit before the launch return arrives,
/// and the event relies on it to match back to which launch it was.
public struct DevicePluginExitEvent: Sendable, Equatable {
    public let pluginID: String
    public let pid: Int32
    public let terminationStatus: Int32

    public init(pluginID: String, pid: Int32, terminationStatus: Int32) {
        self.pluginID = pluginID
        self.pid = pid
        self.terminationStatus = terminationStatus
    }
}

/// Source of plugin process output streams: the host creates pipes for stdout and stderr separately to capture them.
public enum DevicePluginOutputStream: Sendable, Equatable {
    case standardOutput
    case standardError
}

/// Plugin process output event: carries complete lines in batches per stream. Line splitting (including the residual line at EOF) is a mechanism
/// responsibility of the hosting side; consumers do not touch byte buffers.
public struct DevicePluginOutputEvent: Sendable, Equatable {
    public let pluginID: String
    public let stream: DevicePluginOutputStream
    public let lines: [String]

    public init(pluginID: String, stream: DevicePluginOutputStream, lines: [String]) {
        self.pluginID = pluginID
        self.stream = stream
        self.lines = lines
    }
}

/// Classification of plugin process launch failures; a spawn failure is usually a missing entry or a permission problem, a persistent fault,
/// and the coordinator decides not to retry automatically.
public enum DevicePluginProcessError: Error, Sendable, Equatable {
    case entryNotFound(String)
    case launchFailed(String)
}

/// Plugin process hosting port: launch spawns with the launch command (self-contained entry or engine-interpreted entry),
/// injected environment variables are merged on top of the parent environment (dependencies such as the plugin's own PATH are inherited this way); a process
/// stays in the table until its exit event arrives, so launching again while a process of the same plugin id has not exited
/// is rejected as launchFailed (single flight). Exits are reported through exitEvents (exactly one per process, carrying
/// pid and status code), and stdout/stderr are captured by host-created pipes and reported line by line through outputEvents
/// -- the pipes must be drained continuously, otherwise a full pipe blocks the plugin process. The restart policy, stop timing and
/// the timing of SIGKILL escalation are not in this port -- the source of truth for policy belongs to process management.
public protocol DevicePluginProcessHostPort: Sendable {
    /// Returns the plugin process pid. The command's executable is determined by command: in self-contained mode the entry's
    /// executable bit is validated, in engine mode the existence of the entry file is validated (execution belongs to the interpreter).
    func launch(
        plugin: DiscoveredDevicePlugin,
        command: DevicePluginLaunchCommand,
        environment: [String: String]
    ) async throws(DevicePluginProcessError) -> Int32
    /// Sends SIGTERM; the table entry stays until the exit event arrives.
    func terminate(pluginID: String) async
    /// Sends SIGKILL; the table entry likewise stays until the exit event arrives.
    func forceTerminate(pluginID: String) async
    var exitEvents: AsyncStream<DevicePluginExitEvent> { get }
    var outputEvents: AsyncStream<DevicePluginOutputEvent> { get }
}
