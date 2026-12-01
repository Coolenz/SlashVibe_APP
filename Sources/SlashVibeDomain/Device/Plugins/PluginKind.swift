import Foundation

/// Plugin kind: manifest `kind`. Defaults to device plugin; unknown values are explicitly reported as errors during scan and import,
/// and are not launched as device plugins (docs/modules/Plugins/plugin-package-v1.md "Plugin Kind (`kind`)").
public enum PluginKind: String, Sendable, Equatable {
    /// Resident process, talks to the host through PluginLink, may declare an in-App page.
    case device
    /// The entry is a speech recognition adapter (docs/modules/VoiceInput/speech-adapter-protocol-v1.md):
    /// no resident process, launched once per dictation by the recognition pipeline.
    case speechRecognition = "speech-recognition"

    /// The attributes of this kind, bound here and nowhere else; host mechanisms read them instead of comparing kinds (`PluginKindAttributes`).
    public var attributes: PluginKindAttributes {
        switch self {
        case .device:
            PluginKindAttributes(lifecycle: .longRunning, showsOnDeviceScreen: true, allowsPage: true)
        case .speechRecognition:
            PluginKindAttributes(lifecycle: .oneShot, showsOnDeviceScreen: false, allowsPage: false)
        }
    }
}

/// Reserved config items of a speech recognition plugin: whichever is declared, the host hands it to the adapter per protocol v1
/// (`apiKey` → `SLASHVIBE_API_KEY`, `model` → `start.model`, `endpoint` → `start.endpoint`).
public enum SpeechPluginConfigKey {
    public static let apiKey = "apiKey"
    public static let model = "model"
    public static let endpoint = "endpoint"
}

/// Context switches of a recognition plugin, managed by the host per plugin id (not declared in the manifest; all recognition plugins have them):
/// screen context (AX) and OCR are ANDed with the global switches in Settings › Voice, while hotwords look only here (there is no global hotword switch).
/// All on for plugins that were never set.
public struct SpeechPluginContextSwitches: Sendable, Equatable, Codable {
    public var screenContext: Bool
    public var screenOCR: Bool
    public var hotwords: Bool

    public static let unrestricted = SpeechPluginContextSwitches(screenContext: true, screenOCR: true, hotwords: true)

    public init(screenContext: Bool, screenOCR: Bool, hotwords: Bool) {
        self.screenContext = screenContext
        self.screenOCR = screenOCR
        self.hotwords = hotwords
    }
}

/// Literal format of an API Key: Keys of every service consist only of visible ASCII characters. When other characters slip in (e.g. pressing Option+S in a masked
/// input field types `ß`), the server only replies "unauthenticated", and the user can neither see nor find the cause,
/// so a recognition plugin's `apiKey` is rejected before saving. Leading and trailing whitespace is trimmed separately and does not count as a format error.
public enum SpeechAPIKeyFormat {
    public static func isWellFormed(_ key: String) -> Bool {
        key.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }
}
