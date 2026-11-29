import Foundation

/// Capability discovery (the client model of GET /v1/speech/capabilities, mirroring the server spec).
public struct SpeechCapabilities: Sendable, Equatable {
    public var asrProviders: [ASRProviderCapability]
    public var polishProviders: [PolishProviderCapability]
    /// Scene keys that support scene polish (ai/email/work-im/personal-chat/other); empty = the server has no scene templates configured,
    /// and the client does not upload sceneContext (sending it would make the whole session rejected with WS_CONFIG_INVALID).
    public var polishScenes: [String]
    /// Scene → supported style levels (tone levels + structured level, including formal); nil/empty = the server has no style levels configured,
    /// and the client treats it as "formal only" and shows no style selection. If the selected level is unsupported for the scene, the server falls back to formal.
    public var polishStyleLevels: [String: [StyleLevel]]?
    public var timeouts: SpeechTimeouts

    public init(
        asrProviders: [ASRProviderCapability],
        polishProviders: [PolishProviderCapability],
        polishScenes: [String] = [],
        polishStyleLevels: [String: [StyleLevel]]? = nil,
        timeouts: SpeechTimeouts
    ) {
        self.asrProviders = asrProviders
        self.polishProviders = polishProviders
        self.polishScenes = polishScenes
        self.polishStyleLevels = polishStyleLevels
        self.timeouts = timeouts
    }

    /// Style levels available for the given scene; formal only when there is no style-level capability or the scene is not in the matrix.
    /// An unknown scene falls back to other (the same scope as the server's SupportedStyles), then to formal.
    public func availableStyleLevels(for scene: Scene) -> [StyleLevel] {
        guard let levels = polishStyleLevels, !levels.isEmpty else { return [.formal] }
        if let direct = levels[scene.rawValue], !direct.isEmpty { return direct }
        if let fallback = levels[Scene.other.rawValue], !fallback.isEmpty { return fallback }
        return [.formal]
    }

    /// Resolve the style level actually uploaded for this request: nil = formal / key omitted.
    /// No special cases per scene; everything is decided by the matrix (ai = formal+structured); once the matrix is broadcast,
    /// a selected level the scene does not support → nil (the same scope as the server's fallback to formal when a level is missing).
    /// When the matrix is not broadcast the user's choice is still uploaded (old servers ignore unknown fields; new servers fall back to formal).
    public func styleLevelForRequest(preferred: StyleLevel?, scene: Scene) -> StyleLevel? {
        guard let preferred, preferred != .formal else { return nil }
        guard let levels = polishStyleLevels, !levels.isEmpty else { return preferred }
        return availableStyleLevels(for: scene).contains(preferred) ? preferred : nil
    }
}

/// Capabilities and limits of a single ASR provider.
/// Hierarchy: `models` is a flat list of model names; `languages`/the three hot-word limits/`sampleRates`/
/// `maxSessionSeconds` all hang at the provider level (consistent with the backend caps structure, not per-model).
public struct ASRProviderCapability: Sendable, Equatable {
    public var name: String
    public var models: [String]
    public var languages: [String]   // hangs at provider level; empty = unrestricted/auto-detect
    public var maxHotWords: Int      // 0 = hot words unsupported
    public var maxHotWordItemChars: Int   // per-hot-word character cap (counted in runes); strictly validated by the server in session.start
    public var maxHotWordChars: Int       // total hot-word character cap (counted in runes); 0 = unlimited
    public var sampleRates: [Int]
    /// Server spec: single-session duration cap (seconds). In the backend implementation it is a mirror of `timeouts.maxSession`,
    /// and client logic does not read it (it uniformly uses `timeouts.maxSession`); it is kept only for display/debug identification of the server spec.
    public var maxSessionSeconds: Int

    public init(
        name: String,
        models: [String],
        languages: [String],
        maxHotWords: Int,
        maxHotWordItemChars: Int,
        maxHotWordChars: Int,
        sampleRates: [Int],
        maxSessionSeconds: Int
    ) {
        self.name = name
        self.models = models
        self.languages = languages
        self.maxHotWords = maxHotWords
        self.maxHotWordItemChars = maxHotWordItemChars
        self.maxHotWordChars = maxHotWordChars
        self.sampleRates = sampleRates
        self.maxSessionSeconds = maxSessionSeconds
    }
}

public struct PolishProviderCapability: Sendable, Equatable {
    public var name: String
    public var models: [String]

    public init(name: String, models: [String]) {
        self.name = name
        self.models = models
    }
}

/// 7-dimension timeouts (the wire is ms, decoded to Duration).
public struct SpeechTimeouts: Sendable, Equatable {
    public var handshake: Duration
    public var firstAudio: Duration
    public var audioIdle: Duration
    public var noSpeech: Duration
    public var maxSession: Duration
    public var finalizeSettle: Duration
    public var polish: Duration

    public init(
        handshake: Duration,
        firstAudio: Duration,
        audioIdle: Duration,
        noSpeech: Duration,
        maxSession: Duration,
        finalizeSettle: Duration,
        polish: Duration
    ) {
        self.handshake = handshake
        self.firstAudio = firstAudio
        self.audioIdle = audioIdle
        self.noSpeech = noSpeech
        self.maxSession = maxSession
        self.finalizeSettle = finalizeSettle
        self.polish = polish
    }
}

public protocol SpeechCapabilitiesSource: Sendable {
    func load() async throws -> SpeechCapabilities   // 15min TTL cache lives in the implementation
    /// Clear the cache; the next `load()` is forced to go to the network. Idempotent, does not trigger a fetch.
    func invalidate() async
}

/// Capability discovery error (domain shape). The infra adapter translates auth/HTTP/parse errors into this type at the boundary.
public enum SpeechCapabilitiesError: LocalizedError, Sendable, Equatable {
    case server(code: String, message: String)   // server business error ({code, message})
    case invalidResponse                          // non-HTTP / parse failure

    public var errorDescription: String? {
        switch self {
        case .server(let code, let message):
            return "[\(code)] \(message)"
        case .invalidResponse:
            return "Speech capabilities returned an invalid response."
        }
    }
}
