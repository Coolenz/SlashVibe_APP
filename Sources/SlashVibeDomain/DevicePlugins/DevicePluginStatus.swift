import Foundation

/// Runtime state of a single plugin. The phase is derived from enablement state, process facts and connection state; the derivation is in process management
/// (docs/modules/EmbeddedSystemIntegration/plugin-process-lifecycle.md "Phases");
/// connection state is only a derivation input and is not published on its own.
public struct DevicePluginStatus: Sendable, Equatable {
    public let manifest: DevicePluginManifest
    public var process: DevicePluginProcessPhase
    /// Diagnosis of launch-time engine resolution (BYOR): nil = nothing declared or already satisfied; refreshed with each launch attempt,
    /// after the environment is fixed, clicking "Restart plugin" again recovers it, no reinstall needed.
    public var engineIssue: DevicePluginEngineIssue?
    /// Reason for `launchFailed`; nil for other phases.
    public var failure: DevicePluginLaunchFailure?
    /// Sidebar badge set by the plugin; nil = none.
    public var badge: String?
    /// Plugin install directory (pages, icons and component-tree images are taken from here).
    public var directory: URL?

    public init(
        manifest: DevicePluginManifest,
        process: DevicePluginProcessPhase,
        engineIssue: DevicePluginEngineIssue? = nil,
        failure: DevicePluginLaunchFailure? = nil,
        badge: String? = nil,
        directory: URL? = nil
    ) {
        self.failure = failure
        self.directory = directory
        self.manifest = manifest
        self.process = process
        self.engineIssue = engineIssue
        self.badge = badge
    }
}

public enum DevicePluginProcessPhase: Sendable, Equatable {
    /// Disabled by the user: no process, and not launched at the next host start either.
    case disabled
    /// Enabled speech recognition plugin: no resident process, launched once per dictation.
    case onDemand
    /// Launching, or stop has been requested and it wraps up per the enablement state after exit.
    case launching
    /// Process alive, handshake not yet done.
    case waitingForConnection
    /// Handshaken, the plugin has not sent ready yet.
    case initializing
    /// Connected and the plugin is ready.
    case running
    case restarting(nextDelaySeconds: TimeInterval)
    /// Entry missing, permission problem or engine not ready: enablement state unchanged, no automatic retry within this host run.
    case launchFailed
}

extension DevicePluginStatus {
    /// Same-source reading of enablement state: after a disable is persisted the phase is immediately derived as `.disabled`, without waiting for the process to exit.
    public var isEnabled: Bool { process != .disabled }

    /// Plugin options for Settings › Voice › Recognition service: enabled speech recognition plugins, sorted by display name.
    public static func speechRecognitionEntries(_ plugins: [DevicePluginStatus]) -> [DevicePluginStatus] {
        sortedByName(plugins.filter { $0.isEnabled && $0.manifest.kind == .speechRecognition })
    }

    /// Entry set for the sidebar "Plugins" group and plugin page routes: enabled and declaring an in-App page, sorted by display name.
    public static func pageEntries(_ plugins: [DevicePluginStatus]) -> [DevicePluginStatus] {
        sortedByName(plugins.filter { $0.isEnabled && $0.manifest.page != nil })
    }

    private static func sortedByName(_ plugins: [DevicePluginStatus]) -> [DevicePluginStatus] {
        plugins.sorted { $0.manifest.displayName.localizedStandardCompare($1.manifest.displayName) == .orderedAscending }
    }
}
