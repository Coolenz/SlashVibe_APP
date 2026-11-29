import Foundation

/// User settings for recording input (persisted by the Settings layer, read by the runner each session).
/// Model fields can be set explicitly; nil = not uploaded, and the server falls back to the first item of its own configuration (consistent with the first item of the caps list for that capability).
/// The provider does not appear on the settings surface (it is implicitly decided by the provider the selected model belongs to).
public struct VoiceInputSettings: Sendable, Equatable {
    /// Whether polish is enabled.
    public var polishEnabled: Bool
    /// Recognition language; nil = auto-detect.
    public var language: String?
    /// Capture sample rate (aligned with caps sampleRates, e.g. 16000).
    public var sampleRate: Int
    /// ASR model; nil = not uploaded, and the server falls back to the first item of its own configuration (consistent with the first item of the caps list for that capability).
    public var asrModel: String?
    /// Polish model; nil = not uploaded, and the server falls back to the first item of its own configuration (consistent with the first item of the caps list for that capability).
    public var polishModel: String?
    /// Scene awareness master switch (on by default): when off, scene context is not uploaded (sceneContext omitted),
    /// and the server polishes with the generic template; local source classification still runs, and AX/OCR capture are each controlled by their own switches.
    public var scenePolishEnabled: Bool
    /// Per-scene output style level (tone levels + structured level). A missing key / formal = formal level.
    /// Request construction takes one level for the current scene and injects it into polish.styleLevel (filtered by the caps matrix,
    /// ai = formal+structured; polish-layer session-level config).
    public var polishStyleLevelByScene: [Scene: StyleLevel]
    /// AX screen capture (the focused App's accessibility tree), strongly dependent on Accessibility authorization, effective in all scenes (no AI special case).
    /// One capture is consumed two ways: ASR context lines (context.asr, feeding second-pass recognition enhancement, independent of the polish chain)
    /// and polish context (the AX part of sceneContext.screenLines, uploaded along the scene-awareness chain).
    public var useAXApplicationContext: Bool
    /// Frozen-window screenshot OCR text capture, strongly dependent on Screen Recording authorization (authorization does not take effect hot; a restart is needed).
    /// Effective in all scenes; feeds only the polish chain (the OCR lines of sceneContext) and is unrelated to the ASR context.
    public var useScreenOCRContext: Bool
    /// Recognition chain. A custom service does recognition only: no login, no caps fetch, no polish or scene context.
    public var speechEngine: SpeechEngine

    public init(
        polishEnabled: Bool,
        language: String?,
        sampleRate: Int,
        asrModel: String? = nil,
        polishModel: String? = nil,
        scenePolishEnabled: Bool = true,
        polishStyleLevelByScene: [Scene: StyleLevel] = [:],
        useAXApplicationContext: Bool = false,
        useScreenOCRContext: Bool = false,
        speechEngine: SpeechEngine = .slashVibeCloud
    ) {
        self.polishEnabled = polishEnabled
        self.language = language
        self.sampleRate = sampleRate
        self.asrModel = asrModel
        self.polishModel = polishModel
        self.scenePolishEnabled = scenePolishEnabled
        self.polishStyleLevelByScene = polishStyleLevelByScene
        self.useAXApplicationContext = useAXApplicationContext
        self.useScreenOCRContext = useScreenOCRContext
        self.speechEngine = speechEngine
    }

    /// Context switches merged into the recognition plugin: screen context and OCR can only be turned off by the plugin, not turned on.
    public func applying(_ switches: SpeechPluginContextSwitches) -> VoiceInputSettings {
        var settings = self
        settings.useAXApplicationContext = useAXApplicationContext && switches.screenContext
        settings.useScreenOCRContext = useScreenOCRContext && switches.screenOCR
        return settings
    }
}
