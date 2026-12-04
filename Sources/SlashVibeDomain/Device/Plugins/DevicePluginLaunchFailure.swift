import Foundation

/// Reason a plugin landed in `launchFailed`: the UI uses it to tell the user who can fix it and how; the host-side raw details
/// (error, exit code) are written separately to the plugin's output log. The enabled state does not change; a manual restart clears it.
public enum DevicePluginLaunchFailure: Sendable, Equatable {
    /// Entry missing, not executable, or spawning the process threw: a problem with the plugin package.
    case spawnFailed
    /// The declared engine is not installed or its version is too old: restart after the user installs it.
    case engineNotReady(DevicePluginEngineIssue)
    /// Consecutive crashes (never ready in between) reached the limit, automatic restart stops: a problem with the plugin itself.
    case crashLoop(crashes: Int)
    /// The process started but was not ready within the time limit (handshake rejected, protocol version mismatch, hang): a problem with the plugin itself.
    case notReady(timeoutSeconds: TimeInterval)
    /// The plugin connection service did not start during this host run: no plugin can start, reopen SlashVibe.
    case serviceUnavailable
}
