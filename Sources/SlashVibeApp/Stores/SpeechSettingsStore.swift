import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

struct SpeechSettingsSnapshot: Codable, Equatable, Sendable {
    /// Whether polish is enabled.
    var polishEnabled: Bool
    /// Recognition language; empty string = auto-detect. Values must align with the languages of the caps provider.
    var speechLanguage: String
    /// Capture sample rate (aligned with caps sampleRates).
    var sampleRate: Int
    /// ASR model; empty string = not sent up, and the server falls back to the first item of its configuration (consistent with the first item of that capability list in caps).
    /// Hard-coding a model ID at the factory is forbidden — when the backend changes its recommendation it only changes the YAML order, with no need to ship a client version.
    var asrModel: String
    /// Polish model; empty string = not sent up, and the server falls back to the first item of its configuration (consistent with the first item of that capability list in caps).
    var polishModel: String
    /// Master switch for scene awareness (on by default): when off, no context is sent up and the server polishes with a generic template.
    var scenePolishEnabled: Bool
    /// Per-scene output style tier (tone tier + structured tier). A missing key = the formal tier. Takes effect only when scene awareness is on.
    var polishStyleLevelByScene: [Scene: StyleLevel]
    /// AX screen capture (the focused app's accessibility tree); on by default; actual capture still requires Accessibility authorization.
    /// Effective in all scenes, one capture consumed by two paths: context.asr (recognition enhancement, independent of the polish chain)
    /// + sceneContext (polish context, following the scene awareness chain).
    var useAXApplicationContext: Bool
    /// Frozen-window screenshot OCR capture; strongly depends on Screen Recording authorization (authorization does not take effect hot, a restart is needed),
    /// on by default, not captured without authorization; permission state does not change the user preference. Looks only at this switch and is decoupled from the polish chain: OCR lines feed the polish merge lines (sceneContext),
    /// and when the AX final state is empty it falls back to feed context.asr (second-pass recognition, within the 2.5s budget from capture start).
    var useScreenOCRContext: Bool
    /// Whether the transcription stays on the clipboard after a successful paste (enters clipboard history). false (default) = restore the original clipboard after confirming the target has consumed it;
    /// when it cannot be confirmed, the transcription is kept, so the target app does not paste stale content.
    var keepsTranscriptInClipboardHistory: Bool
    /// Recognition pipeline: `slashvibe-cloud`, `plugin:<manifest id>`, or an empty string (not selected).
    /// Unrecognized old values (such as the removed adapter path `local-command`) are normalized by `SpeechEngine(storedID:)`.
    /// The `customSpeechConfigs` key written by old versions is ignored on decode.
    var speechEngineID: String
    /// Context switches of recognition plugins, stored by plugin id; plugins never set are fully on (`SpeechPluginContextSwitches.unrestricted`).
    /// Not cleared on plugin uninstall; reinstalling the same id reuses it.
    var speechPluginContextSwitches: [String: SpeechPluginContextSwitches]

    static let cloudEngineID = SpeechEngine.slashVibeCloud.storedID

    init(
        polishEnabled: Bool,
        speechLanguage: String,
        sampleRate: Int,
        asrModel: String = "",
        polishModel: String = "",
        scenePolishEnabled: Bool = true,
        polishStyleLevelByScene: [Scene: StyleLevel] = [:],
        useAXApplicationContext: Bool = true,
        useScreenOCRContext: Bool = true,
        keepsTranscriptInClipboardHistory: Bool = false,
        speechEngineID: String = SpeechSettingsSnapshot.cloudEngineID,
        speechPluginContextSwitches: [String: SpeechPluginContextSwitches] = [:]
    ) {
        self.polishEnabled = polishEnabled
        self.speechLanguage = speechLanguage
        self.sampleRate = sampleRate
        self.asrModel = asrModel
        self.polishModel = polishModel
        self.scenePolishEnabled = scenePolishEnabled
        self.polishStyleLevelByScene = polishStyleLevelByScene
        self.useAXApplicationContext = useAXApplicationContext
        self.useScreenOCRContext = useScreenOCRContext
        self.keepsTranscriptInClipboardHistory = keepsTranscriptInClipboardHistory
        self.speechEngineID = speechEngineID
        self.speechPluginContextSwitches = speechPluginContextSwitches
    }

    /// Factory default: model fields left empty = not sent up, and the server falls back to the first item of its configuration (consistent with the first item of the capabilities list).
    /// Do not hard-code a model ID here — when the backend changes its recommendation it only changes the YAML order, with no need to ship a client version.
    static let `default` = SpeechSettingsSnapshot(
        polishEnabled: true,
        speechLanguage: "en",
        sampleRate: 16_000,
        scenePolishEnabled: true,
        useAXApplicationContext: true,
        useScreenOCRContext: true
    )

    /// Custom decoding: when old persisted data lacks newly added keys, use each key's default instead of failing the whole decode and falling back to
    /// the defaults (which would swallow the user's other settings).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        polishEnabled = try container.decode(Bool.self, forKey: .polishEnabled)
        speechLanguage = try container.decode(String.self, forKey: .speechLanguage)
        sampleRate = try container.decode(Int.self, forKey: .sampleRate)
        asrModel = try container.decodeIfPresent(String.self, forKey: .asrModel) ?? ""
        polishModel = try container.decodeIfPresent(String.self, forKey: .polishModel) ?? ""
        scenePolishEnabled = try container.decodeIfPresent(Bool.self, forKey: .scenePolishEnabled) ?? true
        let rawStyleMap = try container.decodeIfPresent([String: StyleLevel].self, forKey: .polishStyleLevelByScene) ?? [:]
        polishStyleLevelByScene = Dictionary(
            uniqueKeysWithValues: rawStyleMap.compactMap { (key, style) in
                Scene(rawValue: key).map { ($0, style) }
            }
        )
        useAXApplicationContext = try container.decodeIfPresent(Bool.self, forKey: .useAXApplicationContext) ?? true
        useScreenOCRContext = try container.decodeIfPresent(Bool.self, forKey: .useScreenOCRContext) ?? true
        keepsTranscriptInClipboardHistory = try container.decodeIfPresent(Bool.self, forKey: .keepsTranscriptInClipboardHistory) ?? false
        speechEngineID = try container.decodeIfPresent(String.self, forKey: .speechEngineID) ?? Self.cloudEngineID
        speechPluginContextSwitches = try container.decodeIfPresent(
            [String: SpeechPluginContextSwitches].self, forKey: .speechPluginContextSwitches) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(polishEnabled, forKey: .polishEnabled)
        try container.encode(speechLanguage, forKey: .speechLanguage)
        try container.encode(sampleRate, forKey: .sampleRate)
        try container.encode(asrModel, forKey: .asrModel)
        try container.encode(polishModel, forKey: .polishModel)
        try container.encode(scenePolishEnabled, forKey: .scenePolishEnabled)
        try container.encode(
            Dictionary(uniqueKeysWithValues: polishStyleLevelByScene.map { ($0.key.rawValue, $0.value) }),
            forKey: .polishStyleLevelByScene
        )
        try container.encode(useAXApplicationContext, forKey: .useAXApplicationContext)
        try container.encode(useScreenOCRContext, forKey: .useScreenOCRContext)
        try container.encode(keepsTranscriptInClipboardHistory, forKey: .keepsTranscriptInClipboardHistory)
        try container.encode(speechEngineID, forKey: .speechEngineID)
        try container.encode(speechPluginContextSwitches, forKey: .speechPluginContextSwitches)
    }

    private enum CodingKeys: String, CodingKey {
        case polishEnabled
        case speechLanguage
        case sampleRate
        case asrModel
        case polishModel
        case scenePolishEnabled
        case polishStyleLevelByScene
        case useAXApplicationContext
        case useScreenOCRContext
        case keepsTranscriptInClipboardHistory
        case speechEngineID
        case speechPluginContextSwitches
    }

    var speechEngine: SpeechEngine {
        SpeechEngine(storedID: speechEngineID)
    }

    func contextSwitches(pluginID: String) -> SpeechPluginContextSwitches {
        speechPluginContextSwitches[pluginID] ?? .unrestricted
    }

    /// Settings actually used by dictation: when a recognition plugin is selected, merge in its context switches (screen context and OCR take "global AND plugin").
    var effectiveVoiceInputSettings: VoiceInputSettings {
        let settings = voiceInputSettings
        guard case .plugin(let id) = settings.speechEngine else { return settings }
        return settings.applying(contextSwitches(pluginID: id))
    }

    /// When a recognition plugin is selected and it has turned hot words off, the personal dictionary is not sent.
    var sendsHotWords: Bool {
        guard case .plugin(let id) = speechEngine else { return true }
        return contextSwitches(pluginID: id).hotwords
    }

    /// Settings consumed by the runner. Empty language → nil (auto-detect); empty model → nil (backend default).
    var voiceInputSettings: VoiceInputSettings {
        VoiceInputSettings(
            polishEnabled: polishEnabled,
            language: speechLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : speechLanguage,
            sampleRate: sampleRate,
            asrModel: asrModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : asrModel,
            polishModel: polishModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : polishModel,
            scenePolishEnabled: scenePolishEnabled,
            polishStyleLevelByScene: polishStyleLevelByScene,
            useAXApplicationContext: useAXApplicationContext,
            useScreenOCRContext: useScreenOCRContext,
            speechEngine: speechEngine
        )
    }

    static func load(from defaults: UserDefaults) -> SpeechSettingsSnapshot {
        guard let data = defaults.data(forKey: AppPreferenceKeys.SpeechSettings.configuration),
              let snapshot = try? JSONDecoder().decode(SpeechSettingsSnapshot.self, from: data)
        else {
            // No persisted data or the data is corrupted: start from defaults (on corruption do not write back, so the user sets it again)
            return SpeechSettingsSnapshot.default
        }
        return snapshot
    }

    /// The capture layer reads the currently configured sample rate (for scenarios without a store instance, such as the composition layer's capture source construction).
    static func storedSampleRate(from defaults: UserDefaults) -> Int {
        load(from: defaults).sampleRate
    }
}

@MainActor
final class SpeechSettingsStore: ObservableObject {
    @Published private(set) var snapshot: SpeechSettingsSnapshot

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        self.snapshot = SpeechSettingsSnapshot.load(from: defaults)
    }

    var polishEnabled: Bool {
        snapshot.polishEnabled
    }

    var speechLanguage: String {
        snapshot.speechLanguage
    }

    var sampleRate: Int {
        snapshot.sampleRate
    }

    var asrModel: String {
        snapshot.asrModel
    }

    var polishModel: String {
        snapshot.polishModel
    }

    var useAXApplicationContext: Bool {
        snapshot.useAXApplicationContext
    }

    var useScreenOCRContext: Bool {
        snapshot.useScreenOCRContext
    }

    var scenePolishEnabled: Bool {
        snapshot.scenePolishEnabled
    }

    var polishStyleLevelByScene: [Scene: StyleLevel] {
        snapshot.polishStyleLevelByScene
    }

    var keepsTranscriptInClipboardHistory: Bool {
        snapshot.keepsTranscriptInClipboardHistory
    }

    var voiceInputSettings: VoiceInputSettings {
        snapshot.voiceInputSettings
    }

    /// The pipeline actually in effect (unrecognized old values are already normalized).
    var speechEngine: SpeechEngine {
        snapshot.speechEngine
    }

    /// The ID of the pipeline actually in effect (unrecognized old values are already normalized by the `speechEngine` rules).
    var speechEngineID: String {
        snapshot.speechEngine.storedID
    }

    var usesSpeechPluginEngine: Bool {
        snapshot.speechEngine != .slashVibeCloud
    }

    func setSpeechEngineID(_ id: String) {
        snapshot.speechEngineID = id
        persist()
    }

    func contextSwitches(pluginID: String) -> SpeechPluginContextSwitches {
        snapshot.contextSwitches(pluginID: pluginID)
    }

    func setContextSwitches(_ switches: SpeechPluginContextSwitches, pluginID: String) {
        snapshot.speechPluginContextSwitches[pluginID] = switches
        persist()
    }

    func setPolishEnabled(_ enabled: Bool) {
        snapshot.polishEnabled = enabled
        persist()
    }

    func setSpeechLanguage(_ language: String) {
        snapshot.speechLanguage = language
        persist()
    }

    func setSampleRate(_ sampleRate: Int) {
        snapshot.sampleRate = sampleRate
        persist()
    }

    func setAsrModel(_ model: String) {
        snapshot.asrModel = model
        persist()
    }

    func setPolishModel(_ model: String) {
        snapshot.polishModel = model
        persist()
    }

    func setUseAXApplicationContext(_ enabled: Bool) {
        snapshot.useAXApplicationContext = enabled
        persist()
    }

    func setUseScreenOCRContext(_ enabled: Bool) {
        snapshot.useScreenOCRContext = enabled
        persist()
    }

    func setScenePolishEnabled(_ enabled: Bool) {
        snapshot.scenePolishEnabled = enabled
        persist()
    }

    func polishStyleLevel(for scene: Scene) -> StyleLevel {
        snapshot.polishStyleLevelByScene[scene] ?? .formal
    }

    /// Set the output style tier of a scene; nil / formal = the formal tier (delete the key from the map).
    func setPolishStyleLevel(_ style: StyleLevel?, for scene: Scene) {
        if let style, style != .formal {
            snapshot.polishStyleLevelByScene[scene] = style
        } else {
            snapshot.polishStyleLevelByScene.removeValue(forKey: scene)
        }
        persist()
    }

    func setKeepsTranscriptInClipboardHistory(_ enabled: Bool) {
        snapshot.keepsTranscriptInClipboardHistory = enabled
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: AppPreferenceKeys.SpeechSettings.configuration)
        }
    }
}
