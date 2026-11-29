import Foundation
import SlashVibeDomain

/// Session factory for the speech recognition plugin: when the dictation key is pressed, launch parameters are fetched on demand through `SpeechPluginLaunchSource`,
/// and if any precondition is not met an error is reported at press time (`CUSTOM_ASR_PLUGIN_UNAVAILABLE` / `_KEY_UNREADABLE` /
/// `_COMMAND_UNAVAILABLE`), rather than failing only after recording has started.
/// For the protocol see docs/modules/VoiceInput/speech-adapter-protocol-v1.md.
public struct SpeechPluginSessionStarter: SpeechSessionStarter {
    private let pluginID: String
    private let launchSource: any SpeechPluginLaunchSource
    /// Written to the plugin log panel (plugin id, text).
    private let note: @Sendable (String, String) -> Void
    private let timeouts: SpeechPluginSessionClient.Timeouts

    public init(
        pluginID: String,
        launchSource: any SpeechPluginLaunchSource,
        note: @escaping @Sendable (String, String) -> Void
    ) {
        self.init(pluginID: pluginID, launchSource: launchSource, note: note, timeouts: .production)
    }

    init(
        pluginID: String,
        launchSource: any SpeechPluginLaunchSource,
        note: @escaping @Sendable (String, String) -> Void,
        timeouts: SpeechPluginSessionClient.Timeouts
    ) {
        self.pluginID = pluginID
        self.launchSource = launchSource
        self.note = note
        self.timeouts = timeouts
    }

    public func start(_ request: SpeechSessionRequest, handshakeTimeout: Duration) async throws -> any SpeechSessionClient {
        let launch: SpeechPluginLaunch
        do {
            launch = try await launchSource.launch(pluginID: pluginID)
        } catch {
            throw SpeechSessionStartError.server(code: Self.errorCode(for: error), message: "plugin \(pluginID): \(error)")
        }
        // In engine mode the interpreter has already been confirmed executable by the resolver; a self-contained entry must itself be executable (a manually dropped directory may have lost +x).
        guard Self.isUsable(launch.command.executableURL) else {
            throw SpeechSessionStartError.server(code: SpeechPluginErrorCode.commandUnavailable, message: launch.command.executableURL.path)
        }
        let pluginID = pluginID
        let note = note
        let client = SpeechPluginSessionClient(configuration: .init(
            command: launch.command,
            environment: launch.environment,
            model: launch.model,
            endpoint: launch.endpoint,
            sampleRate: request.sampleRate,
            language: SpeechPluginText.isoLanguage(request.language),
            hotWords: request.hotWords,
            contextPlanned: request.asrContextPlanned,
            timeouts: timeouts,
            diagnostics: { note(pluginID, $0) }
        ))
        try await client.launch()
        return client
    }

    static func errorCode(for error: SpeechPluginLaunchError) -> String {
        switch error {
        case .notInstalled, .notSpeechPlugin, .disabled: SpeechPluginErrorCode.pluginUnavailable
        case .configUnreadable: SpeechPluginErrorCode.apiKeyUnreadable
        case .engineNotReady: SpeechPluginErrorCode.commandUnavailable
        }
    }

    static func isUsable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: url.path)
    }
}

/// The recognition plugin does not pull backend caps: capabilities and timeouts are given locally.
public struct SpeechPluginCapabilitiesSource: SpeechCapabilitiesSource {
    /// Per-dictation cap of 10 minutes (16 kHz mono WAV is about 19 MB).
    static let maxRecordingSeconds = 10 * 60

    /// The provider name in the capabilities: the plugin does not declare capabilities to the App, so a fixed name is used.
    static let providerName = "speech-plugin"

    public init() {}

    public func load() async throws -> SpeechCapabilities { Self.capabilities }

    public func invalidate() async {}

    public static var capabilities: SpeechCapabilities {
        // The upper limit of waiting for the adapter to reply `done` after key release, plus 10 s of margin.
        let finalizeSettle = SpeechPluginSessionClient.Timeouts.production.done + .seconds(10)
        return SpeechCapabilities(
            asrProviders: [ASRProviderCapability(
                name: providerName,
                models: [],
                languages: [],
                maxHotWords: UserDictionaryLimit.maxWords,
                maxHotWordItemChars: 0,
                maxHotWordChars: 0,
                sampleRates: [16_000, 24_000, 32_000, 44_100, 48_000],
                maxSessionSeconds: maxRecordingSeconds
            )],
            polishProviders: [],
            timeouts: SpeechTimeouts(
                handshake: SpeechPluginSessionClient.Timeouts.production.ready,
                firstAudio: .seconds(20),
                audioIdle: .seconds(20),
                noSpeech: .seconds(120),
                maxSession: .seconds(maxRecordingSeconds) + finalizeSettle,
                finalizeSettle: finalizeSettle,
                polish: .zero
            )
        )
    }
}
