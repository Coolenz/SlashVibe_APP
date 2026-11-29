import Foundation

/// Which recognition chain dictation uses: SlashVibe Cloud (`/v1/speech/ws`, with polish and scene context, login required),
/// or a speech recognition plugin (recognition only; docs/modules/VoiceInput/custom-speech.md).
public enum SpeechEngine: Sendable, Equatable {
    case slashVibeCloud
    /// manifest id. A plugin stays selected after being disabled or uninstalled: on key press it reports an error and does not switch to the cloud.
    case plugin(id: String)

    static let cloudStoredID = "slashvibe-cloud"
    static let pluginStoredIDPrefix = "plugin:"

    /// The value stored in settings: `slashvibe-cloud` or `plugin:<manifest id>`.
    public var storedID: String {
        switch self {
        case .slashVibeCloud: Self.cloudStoredID
        case .plugin(let id): Self.pluginStoredIDPrefix + id
        }
    }

    /// Read back the value stored in settings. Unrecognized values (the removed adapter path `local-command`,
    /// an empty string stored by old open-source builds, etc.) go to the cloud.
    public init(storedID: String) {
        if storedID.hasPrefix(Self.pluginStoredIDPrefix), storedID.count > Self.pluginStoredIDPrefix.count {
            self = .plugin(id: String(storedID.dropFirst(Self.pluginStoredIDPrefix.count)))
        } else {
            self = .slashVibeCloud
        }
    }
}

/// Error codes the custom recognition chain reports to the dictation flow (`SpeechEvent.error` / `SpeechSessionStartError.server`).
/// Application picks copy from them; they do not collide with cloud server error codes.
public enum SpeechPluginErrorCode {
    /// The adapter reports `not-configured`.
    public static let notConfigured = "CUSTOM_ASR_NOT_CONFIGURED"
    /// The recognition plugin's managed config cannot be read (the Key and config are in the same file).
    public static let apiKeyUnreadable = "CUSTOM_ASR_KEY_UNREADABLE"
    /// The adapter reports `network`: no network on this machine.
    public static let networkUnavailable = "CUSTOM_ASR_NETWORK_UNAVAILABLE"
    /// The adapter reports `unreachable`: the recognition service cannot be reached.
    public static let unreachable = "CUSTOM_ASR_UNREACHABLE"
    /// The adapter reports `unauthorized`: the recognition service rejected the Key.
    public static let unauthorized = "CUSTOM_ASR_UNAUTHORIZED"
    /// The adapter reports `quota`: quota exhausted or rate limited.
    public static let quotaExceeded = "CUSTOM_ASR_QUOTA_EXCEEDED"
    /// The selected recognition plugin has been disabled or uninstalled.
    public static let pluginUnavailable = "CUSTOM_ASR_PLUGIN_UNAVAILABLE"
    /// The entry point does not exist or is not executable, or the declared engine is not ready.
    public static let commandUnavailable = "CUSTOM_ASR_COMMAND_UNAVAILABLE"
    /// The adapter exited early, timed out, or produced output that violates the protocol.
    public static let commandFailed = "CUSTOM_ASR_COMMAND_FAILED"
}
