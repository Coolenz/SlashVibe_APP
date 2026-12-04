import Foundation

/// All inputs needed to launch the speech recognition plugin for one dictation: the command (the engine or the entry point itself), the injected environment variables
/// (including `SLASHVIBE_API_KEY`), and the model and service address placed in `start` per protocol v1.
public struct SpeechPluginLaunch: Sendable, Equatable {
    public let command: DevicePluginLaunchCommand
    public let environment: [String: String]
    /// nil = not declared or not filled.
    public let model: String?
    public let endpoint: String?

    public init(
        command: DevicePluginLaunchCommand,
        environment: [String: String],
        model: String?,
        endpoint: String?
    ) {
        self.command = command
        self.environment = environment
        self.model = model
        self.endpoint = endpoint
    }
}

/// Source of the recognition plugin's launch parameters: fetched fresh when the dictation key is pressed, validating that it is installed, is a recognition plugin, is enabled, its config is readable,
/// and its engine is resolvable.
public protocol SpeechPluginLaunchSource: Sendable {
    func launch(pluginID: String) async throws(SpeechPluginLaunchError) -> SpeechPluginLaunch
}

public enum SpeechPluginLaunchError: Error, Sendable, Equatable {
    case notInstalled
    case notSpeechPlugin
    case disabled
    /// The managed config file cannot be read: it must not be sent as an empty Key.
    case configUnreadable
    case engineNotReady(DevicePluginEngineIssue)
}
