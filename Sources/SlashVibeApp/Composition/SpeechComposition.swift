import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

@MainActor
enum SpeechComposition {
    struct Result {
        let speechSettingsStore: SpeechSettingsStore
        let capabilitiesClient: SpeechCapabilitiesClient
        let sceneRulesStore: RemoteSceneRulesSource
        let authenticatedSession: AuthenticatedURLSession
        let applicationTracker: FrontmostApplicationTracker
        let windowSwitchOverlayStore: WindowSwitchOverlayStore
        let windowSwitcher: SystemWindowSwitcher
        let focusedTextTranscriptPublisher: FocusedTextTranscriptPublisher
        let slashVibeMembershipCredentialProvider: LocalCredentialStore
        let slashVibeRefreshTokenCredentialProvider: LocalCredentialStore
        let authSession: SlashVibeAuthSession
        let dictationRetryEngine: DictationTranscriptionRetryEngine
        let coordinator: VoiceSessionCoordinator
    }

    static func make(
        physicalControls: PhysicalControlComposition.Result,
        devicePlugins: DevicePluginCoordinator,
        usageStatsStore: any UsageStatsStore,
        historyRecorder: (any DictationSessionRecorder)? = nil,
        audioRecorder: (any DictationAudioRecorder)? = nil,
        recordingCue: (any DictationRecordingCuePort)? = nil,
        hotWordsProvider: @escaping @Sendable () async -> [String],
        learnFromCorrection: @escaping @Sendable (DictationCorrection) async -> Void
    ) -> Result {
        let slashVibeMembershipCredentialProvider = LocalCredentialStore(
            account: "slashvibe-access-token",
            defaults: AppPreferenceStore.current
        )
        let slashVibeRefreshTokenCredentialProvider = LocalCredentialStore(
            account: "slashvibe-refresh-token",
            defaults: AppPreferenceStore.current
        )

        let speechSettingsStore = SpeechSettingsStore(defaults: AppPreferenceStore.current)

        let authSession = SlashVibeAuthSession(
            accessTokenProvider: slashVibeMembershipCredentialProvider,
            refreshTokenProvider: slashVibeRefreshTokenCredentialProvider,
            makeAuthClient: { SlashVibeAuthClient() }
        )

        let authenticatedSession = AuthenticatedURLSession(accessTokenProvider: authSession)

        // New backend: capabilities + ASR WS both use Bearer + automatic refresh on 401
        let capabilitiesClient = SpeechCapabilitiesClient(
            endpoint: BackendEndpointConfiguration.Speech.capabilitiesURL(
                from: BackendEndpointConfiguration.defaultSpeechOrigin
            ),
            authenticatedSession: authenticatedSession
        )
        let sceneRulesStore = RemoteSceneRulesSource(
            endpoint: BackendEndpointConfiguration.Speech.sceneRulesURL(
                from: BackendEndpointConfiguration.defaultSpeechOrigin
            ),
            authenticatedSession: authenticatedSession,
            bundleRules: BundleSceneRulesLoader.load()
        )
        let cloudSessionStarter = CloudSpeechSessionStarter(
            endpoint: BackendEndpointConfiguration.Speech.websocketURL(
                fromHTTPOrigin: BackendEndpointConfiguration.defaultSpeechOrigin
            ),
            authenticatedSession: authenticatedSession
        )
        // Cloud and the speech recognition plugin coexist: each time dictation starts, one path is chosen by settings (cloud is the default; when signed out, pressing the key prompts to sign in).
        let pluginCapabilities = SpeechPluginCapabilitiesSource()
        let speechEngineRouter = SpeechEngineRouter(
            cloud: SpeechEngineRoute(starter: cloudSessionStarter, capabilities: capabilitiesClient),
            plugin: { pluginID in
                SpeechEngineRoute(
                    starter: SpeechPluginSessionStarter(
                        pluginID: pluginID,
                        launchSource: devicePlugins,
                        note: { pluginID, text in Task { await devicePlugins.appendNote(pluginID: pluginID, text: text) } }
                    ),
                    capabilities: pluginCapabilities
                )
            },
            engine: { SpeechSettingsSnapshot.load(from: AppPreferenceStore.current).speechEngine }
        )

        // When a speech recognition plugin is selected, its context switches are merged in: Screen context and OCR take "global AND plugin", while hot words look only at the plugin.
        // Live dictation and record retry read the same copy.
        let voiceInputSettings: @Sendable () -> VoiceInputSettings = {
            SpeechSettingsSnapshot.load(from: AppPreferenceStore.current).effectiveVoiceInputSettings
        }
        let dictionaryHotWords = hotWordsProvider
        let hotWordsProvider: @Sendable () async -> [String] = {
            guard SpeechSettingsSnapshot.load(from: AppPreferenceStore.current).sendsHotWords else { return [] }
            return await dictionaryHotWords()
        }

        // Failed-record manual retry: reuses the same WS link and the settings/hot-word resolution rules
        let dictationRetryEngine = DictationTranscriptionRetryEngine(
            speechSessionStarter: speechEngineRouter,
            capabilitiesProvider: speechEngineRouter,
            settingsProvider: voiceInputSettings,
            hotWordsProvider: hotWordsProvider,
            logHandler: { message, level in
                SlashVibeLog.log(message, category: .voice, level: level)
            }
        )

        let applicationTracker = FrontmostApplicationTracker()
        let windowSwitchOverlayStore = WindowSwitchOverlayStore()
        let windowSwitcher = SystemWindowSwitcher(
            applicationTracker: applicationTracker,
            previewPublisher: windowSwitchOverlayStore
        )
        let focusedTextTranscriptPublisher = FocusedTextTranscriptPublisher(
            applicationTracker: applicationTracker,
            keepsTranscriptInClipboardHistory: {
                SpeechSettingsSnapshot.load(from: AppPreferenceStore.current).keepsTranscriptInClipboardHistory
            }
        )
        let sceneEnvironmentCapturer = SceneEnvironmentCaptureAdapter(
            applicationTracker: applicationTracker,
            rulesProvider: sceneRulesStore,
            focusedElementProvider: focusedTextTranscriptPublisher
        )
        let screenLineCapturer = VisionHostScreenLineCaptureAdapter(
            windowProvider: focusedTextTranscriptPublisher
        )
        let sceneClassifier = DefaultSceneClassifier(rulesProvider: sceneRulesStore)

        let autoLearningPublisher = AutoLearningTranscriptPublisher(
            base: focusedTextTranscriptPublisher,
            observer: AXDictationEditObserver(),
            isEnabled: {
                AppPreferenceStore.current.object(forKey: AppPreferenceKeys.Dictionary.autoLearnEnabled) as? Bool ?? true
            },
            learn: learnFromCorrection)
        let coordinator = VoiceSessionCoordinator(
            physicalControlSource: physicalControls.physicalControlSource,
            audioInputSource: physicalControls.audioInputSource,
            speechSessionStarter: speechEngineRouter,
            capabilitiesProvider: speechEngineRouter,
            transcriptPublisher: autoLearningPublisher,
            transcriptTargetCapturer: focusedTextTranscriptPublisher,
            settingsProvider: voiceInputSettings,
            hotWordsProvider: hotWordsProvider,
            sceneEnvironmentCapturer: sceneEnvironmentCapturer,
            screenLineCapturer: screenLineCapturer,
            sceneClassifier: sceneClassifier,
            windowSwitcher: windowSwitcher,
            returnKeyHandler: CGEventInputAdapter.returnKey,
            undoTextInputHandler: CGEventInputAdapter.undoTextInput,
            stopSessionHandler: { Task { @MainActor in await CGEventInputAdapter.stopFocusedAgentTask() } },
            logHandler: { message, level in
                SlashVibeLog.log(message, category: .voice, level: level)
            },
            usageStatsStore: usageStatsStore,
            audioRecorder: audioRecorder,
            historyRecorder: historyRecorder,
            networkInterfaceStatus: NetworkPathMonitorStatusSource(),
            authTokenProvider: authSession,
            recordingCue: recordingCue
        )

        return Result(
            speechSettingsStore: speechSettingsStore,
            capabilitiesClient: capabilitiesClient,
            sceneRulesStore: sceneRulesStore,
            authenticatedSession: authenticatedSession,
            applicationTracker: applicationTracker,
            windowSwitchOverlayStore: windowSwitchOverlayStore,
            windowSwitcher: windowSwitcher,
            focusedTextTranscriptPublisher: focusedTextTranscriptPublisher,
            slashVibeMembershipCredentialProvider: slashVibeMembershipCredentialProvider,
            slashVibeRefreshTokenCredentialProvider: slashVibeRefreshTokenCredentialProvider,
            authSession: authSession,
            dictationRetryEngine: dictationRetryEngine,
            coordinator: coordinator
        )
    }
}
