import Foundation

/// Runtime state published by process management for each plugin: phase, consecutive restart count and engine diagnosis
/// (docs/modules/EmbeddedSystemIntegration/plugin-process-lifecycle.md).
/// `restartAttempt` resets to zero when the plugin becomes ready or after a manual restart; `engineIssue` is carried only when the engine is not ready,
/// in which case the phase is "launch failed".
public struct DevicePluginProcessState: Sendable, Equatable {
    public var phase: DevicePluginProcessPhase
    public var restartAttempt: Int
    public var engineIssue: DevicePluginEngineIssue?
    /// Reason for `launchFailed`; nil for other phases.
    public var failure: DevicePluginLaunchFailure?

    public init(
        phase: DevicePluginProcessPhase,
        restartAttempt: Int = 0,
        engineIssue: DevicePluginEngineIssue? = nil,
        failure: DevicePluginLaunchFailure? = nil
    ) {
        self.phase = phase
        self.restartAttempt = restartAttempt
        self.engineIssue = engineIssue
        self.failure = failure
    }
}
