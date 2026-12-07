import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
import SwiftUI

/// Night presentation of the existing speech settings and capability-backed options.
/// Persistence, permission checks and model reconciliation remain in the original stores.
struct VoicePageView: View {
    @Environment(\.locale) private var interfaceLocale
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appServices: AppServices
    @ObservedObject private var speechSettings: SpeechSettingsStore
    @ObservedObject private var pluginStore: DevicePluginStore
    @StateObject private var model: VoicePageModel
    @StateObject private var pluginConfig: SpeechPluginConfigModel
    @AppStorage(AppPreferenceKeys.Dictionary.autoLearnEnabled, store: AppPreferenceStore.current) private var autoLearnEnabled = true

    init(
        usageStatsStore: any UsageStatsStore,
        capabilitiesProvider: any SpeechCapabilitiesSource,
        speechSettings: SpeechSettingsStore,
        devicePlugins: DevicePluginCoordinator,
        pluginStore: DevicePluginStore
    ) {
        self.speechSettings = speechSettings
        self.pluginStore = pluginStore
        _model = StateObject(wrappedValue: VoicePageModel(
            usageStatsStore: usageStatsStore,
            capabilitiesProvider: capabilitiesProvider,
            speechSettings: speechSettings
        ))
        _pluginConfig = StateObject(wrappedValue: SpeechPluginConfigModel(coordinator: devicePlugins))
    }

    var body: some View {
        let _ = interfaceLocale
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(L10n.AppVoice.voiceRecognitionSection)
                SVSettingsCard {
                    Group {
                        VStack(spacing: 0) {
                            engineRows
                            #if DEBUG
                            pickerRow(L10n.AppVoice.voiceAsrModelTitle,
                                selection: setting(\.asrModel, update: speechSettings.setAsrModel),
                                options: modelOptions(model.uiState.caps?.asrProviders.flatMap(\.models) ?? [], stored: speechSettings.asrModel))
                            #endif
                            pickerRow(L10n.AppVoice.voiceLanguageTitle,
                                selection: setting(\.speechLanguage, update: speechSettings.setSpeechLanguage),
                                options: languageOptions, last: !Self.showsEngineeringRows)
                            #if DEBUG
                            pickerRow(L10n.AppVoice.voiceSampleRateTitle,
                                selection: setting(\.sampleRate, update: speechSettings.setSampleRate),
                                options: sampleRateOptions, last: true)
                            #endif
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(L10n.AppVoice.voiceScreenContextSection)
                SVSettingsCard {
                    Group {
                        VStack(spacing: 0) {
                            // Speech recognition plugins can also use it: the Screen row hands off to the adapter via the protocol's `context` message.
                            toggleRow(L10n.AppVoice.voiceAppContextAXTitle, hint: L10n.AppVoice.voiceAppContextAXHint,
                                selection: setting(\.useAXApplicationContext, update: model.setUseAXContext))
                            toggleRow(L10n.AppVoice.voiceAppContextOCRTitle, hint: L10n.AppVoice.voiceAppContextOCRHint,
                                selection: setting(\.useScreenOCRContext, update: model.setUseOCRContext), last: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // Final v133: writing group — polish (including scenario polish), auto-add corrected words, keep out of clipboard history.
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                SVSettingsGroupLabel(AppCopy.voiceWritingGroup)
                SVSettingsCard {
                    Group {
                        VStack(spacing: 0) {
                            toggleRow(L10n.AppVoice.voicePolishTitle, hint: L10n.AppVoice.voicePolishHint,
                                selection: setting(\.polishEnabled, update: speechSettings.setPolishEnabled),
                                disabled: speechSettings.usesSpeechPluginEngine)
                            if speechSettings.polishEnabled, !speechSettings.usesSpeechPluginEngine {
                                #if DEBUG
                                pickerRow(L10n.AppVoice.voicePolishModelTitle,
                                    selection: setting(\.polishModel, update: speechSettings.setPolishModel),
                                    options: modelOptions(model.uiState.caps?.polishProviders.flatMap(\.models) ?? [], stored: speechSettings.polishModel))
                                #endif
                                toggleRow(L10n.AppVoice.voiceSceneTitle, hint: L10n.AppVoice.voiceSceneHint,
                                    selection: setting(\.scenePolishEnabled, update: speechSettings.setScenePolishEnabled))
                            }
                            // Output-style selection was explicitly removed; preserve saved settings.
                            toggleRow(AppCopy.voiceAutoLearn, hint: AppCopy.voiceAutoLearnHint, selection: $autoLearnEnabled)
                            toggleRow(L10n.AppVoice.voiceClipboardHistoryTitle, hint: L10n.AppVoice.voiceClipboardHistoryHint,
                                selection: setting(\.keepsTranscriptInClipboardHistory, update: speechSettings.setKeepsTranscriptInClipboardHistory),
                                last: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task {
            pluginConfig.load()
            await model.load()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await model.refresh() } }
        }
        .onReceive(appServices.recording.usageDidPersistPublisher) { _ in
            Task { await model.refresh() }
        }
        .debugUIHotReloadable()
    }

    private func setting<Value>(_ keyPath: KeyPath<SpeechSettingsStore, Value>, update: @escaping (Value) -> Void) -> Binding<Value> {
        Binding(get: { speechSettings[keyPath: keyPath] }, set: { value in
            Task { @MainActor in
                await Task.yield()
                update(value)
            }
        })
    }

    /// The recognition model, sample rate, and polish model are shown only in development builds; used to decide which row is the last row in the card.
    #if DEBUG
    private static let showsEngineeringRows = true
    #else
    private static let showsEngineeringRows = false
    #endif

    private func pickerRow<Value: Hashable>(_ title: String, selection: Binding<Value>, options: [(Value, String)],
                                            last: Bool = false) -> some View {
        SVSettingsRow(title: title, showsDivider: !last) {
            SVSelect(values: options, selection: selection)
        }
    }

    private func toggleRow(_ title: String, hint: String, selection: Binding<Bool>, last: Bool = false,
                           disabled: Bool = false) -> some View {
        SVSettingsRow(title: title, hint: hint, hintBelow: true, showsDivider: !last) {
            SVSwitch(isOn: selection, label: title, disabled: disabled)
        }
    }

    // MARK: - Recognition service (cloud / speech recognition plugin)

    /// Dropdown = SlashVibe Cloud (marked "Sign-in required" when not signed in) + enabled speech recognition plugins; when the selected plugin is disabled or uninstalled
    /// it is still shown and marked "Disabled", dictation reports an error when the key is pressed, and it does not fall back to the cloud.
    @ViewBuilder
    private var engineRows: some View {
        let engine = speechSettings.speechEngine
        SVSettingsRow(title: L10n.AppVoice.voiceEngineTitle, hint: engineHint(engine), hintBelow: true) {
            HStack(spacing: Theme.Spacing.md) {
                if engine == .slashVibeCloud, !appServices.credentials.isLoggedIn { cloudSignInButton }
                SVSelect(values: engineOptions(engine),
                         selection: setting(\.speechEngineID, update: speechSettings.setSpeechEngineID))
            }
        }
        DictationMicrophoneRow(settings: appServices.audioInputSettings)
        if case .plugin(let id) = engine, isEnabledSpeechPlugin(id), let input = pluginConfig.inputs[id] {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(L10n.AppVoice.voiceEnginePluginSettings(input.displayName))
                        .font(Typography.caption(.medium)).foregroundStyle(Theme.Colors.textMuted)
                    Spacer(minLength: 0)
                    SVSmallButton(title: AppCopy.managePlugins) { AppMenuNavigation.shared.open(.page(.plugins)) }
                }
                .padding(.vertical, Theme.Spacing.sm)
                SpeechPluginContextSwitchRows(pluginID: id, speechSettings: speechSettings)
                PluginConfigForm(plugin: input) { key, value in
                    await pluginConfig.setConfigValue(pluginID: id, key: key, value: value)
                }
            }
            .id(id)
        }
    }

    /// Sign-in entry when cloud is selected but not signed in. Grayed out while waiting for the browser; clicking again when the browser did not open reopens the same sign-in link.
    private var cloudSignInButton: some View {
        let credentials = appServices.credentials
        let status = credentials.signIn.status
        return SVSmallButton(title: AppCopy.signIn, disabled: status == .waitingForBrowser) {
            if status == .browserUnavailable { credentials.reopenBrowserSignIn() } else { credentials.beginBrowserSignIn() }
        }
    }

    private func isEnabledSpeechPlugin(_ id: String) -> Bool {
        DevicePluginStatus.speechRecognitionEntries(pluginStore.plugins).contains { $0.manifest.id == id }
    }

    /// Value = `SpeechEngine.storedID`. Cloud is always the first item, marked "Sign-in required" when not signed in.
    private func engineOptions(_ engine: SpeechEngine) -> [(String, String)] {
        var options = [(SpeechSettingsSnapshot.cloudEngineID, appServices.credentials.isLoggedIn
            ? L10n.AppVoice.voiceEngineCloud : L10n.AppVoice.voiceEngineCloudSignInRequired)]
        let entries = DevicePluginStatus.speechRecognitionEntries(pluginStore.plugins)
        options += entries.map { (SpeechEngine.plugin(id: $0.manifest.id).storedID, $0.manifest.displayName) }
        if case .plugin(let id) = engine, !entries.contains(where: { $0.manifest.id == id }) {
            // A disabled or uninstalled selected item: the plugin name is taken from the snapshot (only the id remains after uninstall).
            let name = pluginStore.status(id)?.manifest.displayName ?? id
            options.append((engine.storedID, L10n.AppVoice.voiceEnginePluginDisabled(name)))
        }
        return options
    }

    private func engineHint(_ engine: SpeechEngine) -> String? {
        switch engine {
        case .slashVibeCloud:
            guard !appServices.credentials.isLoggedIn else { return nil }
            switch appServices.credentials.signIn.status {
            case .idle: return L10n.AppVoice.voiceEngineCloudSignInHint
            case .waitingForBrowser: return L10n.AppVoice.voiceEngineCloudSignInWaiting
            case .browserUnavailable, .failed: return appServices.credentials.signIn.status.copy?.title
            }
        case .plugin(let id):
            return isEnabledSpeechPlugin(id) ? L10n.AppVoice.voiceEngineCustomHint : L10n.AppVoice.voiceEnginePluginUnavailable
        }
    }

    private var languageOptions: [(String, String)] {
        let languages = unique((model.uiState.caps?.asrProviders.flatMap(\.languages) ?? []) + [speechSettings.speechLanguage])
        // Show the language name rather than the code (en → English / its localized name); codes the system does not recognize are shown as is.
        return [("", L10n.AppVoice.voiceLanguageAuto)] + languages.filter { !$0.isEmpty }.map { code in
            (code, interfaceLocale.localizedString(forIdentifier: code)?.localizedCapitalized ?? code)
        }
    }

    private var sampleRateOptions: [(Int, String)] {
        unique((model.uiState.caps?.asrProviders.flatMap(\.sampleRates) ?? []) + [speechSettings.sampleRate])
            .map { ($0, String(format: "%g kHz", Double($0) / 1_000)) }
    }

    private func modelOptions(_ models: [String], stored: String) -> [(String, String)] {
        [("", L10n.AppVoice.voiceModelDefault)] + unique(models + [stored]).filter { !$0.isEmpty }.map { ($0, $0) }
    }

    private func unique<Value: Hashable>(_ values: [Value]) -> [Value] {
        var seen = Set<Value>()
        return values.filter { seen.insert($0).inserted }
    }
}
