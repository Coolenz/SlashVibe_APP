import Foundation

/// Cloud ASR session client (single implementation: connects to /v1/speech/ws).
public protocol SpeechSessionClient: Sendable {
    var events: AsyncStream<SpeechEvent> { get }
    /// Send raw PCM (s16le; the sample rate was declared in session.start).
    func send(pcm: Data) async throws
    /// Send session.finalize to tell the server there is no more audio. A failure (WS disconnect) should be perceived by the state machine immediately.
    func finalize() async throws
    /// Send the late-captured scene context via context.polish (pure capture data: scene/appName/screenLines;
    /// session-level config such as style level is at the polish layer and is not re-sent with this frame). The server accepts it before polish starts and replaces
    /// the scene snapshot as a whole; best-effort: a failure (WS disconnect) can be silent.
    func replaceSceneContext(with context: SceneContextPayload) async throws
    /// Upload the screen lines parsed from AX capture via context.asr: the ASR context is the sole raw material of the second-pass engine's
    /// context.text, fully separate from the polish context. The lines come from the single AX capture in this session
    /// (shared with the AX part of sceneContext); best-effort: a failure is silent and does not block the main chain.
    func sendASRContext(lines: [String]) async throws
    /// Close the WS (called after closed is received, best-effort, no remedy on failure).
    func close() async
    /// The session id delivered by the server's opened frame. opened is consumed while the starter waits for the handshake,
    /// so the session-side event loop never sees it — the implementation must retain it itself (effective in release too, for record persistence and log correlation);
    /// nil when opened was not reached (failure before the handshake) or the implementation does not carry it.
    func serverSessionID() async -> String?
}

/// session.start request parameters.
public struct SpeechSessionRequest: Sendable, Equatable {
    public var model: String               // ASR model (from caps)
    public var sampleRate: Int             // capture sample rate (aligned with AudioInputSource)
    public var language: String?           // nil = auto-detect
    public var hotWords: [String]          // hot words (may be empty)
    public var polish: PolishRequest?      // nil = no polish
    public var sceneContext: SceneContextPayload?  // scene routing context; uploaded only with polish, nil = the server uses the global template
    /// Second-pass resource negotiation: true = declares this session will send context.asr, and after the handshake the server accumulates audio
    /// waiting for lines (2s window) as raw material for the second-pass re-feed; false/default = no wait and no accumulation, and the lines serve only the polish guard, not injected into the second pass.
    /// The semantics is "will attempt capture", not "will succeed" — it is declared even when authorization fails, at the cost of only server-side buffering within the window.
    /// Sessions without screen context capture (such as a record-retry transcription) are always false.
    public var asrContextPlanned: Bool

    public init(
        model: String,
        sampleRate: Int,
        language: String? = nil,
        hotWords: [String] = [],
        polish: PolishRequest? = nil,
        sceneContext: SceneContextPayload? = nil,
        asrContextPlanned: Bool = false
    ) {
        self.model = model
        self.sampleRate = sampleRate
        self.language = language
        self.hotWords = hotWords
        self.polish = polish
        self.sceneContext = sceneContext
        self.asrContextPlanned = asrContextPlanned
    }
}

/// Polish session-level config (the on-the-wire `polish` object, frozen at handshake): provider/model selection + style level.
/// `styleLevel` is at this layer: user config with the same lifecycle
/// as provider/model, which a `context.polish` scene-snapshot replacement cannot touch; nil = formal (the on-the-wire field is not sent,
/// and the server falls back to formal).
public struct PolishRequest: Sendable, Equatable {
    public var provider: String
    public var model: String
    public var styleLevel: StyleLevel?

    public init(provider: String, model: String, styleLevel: StyleLevel? = nil) {
        self.provider = provider
        self.model = model
        self.styleLevel = styleLevel
    }
}

/// Session factory (holds the token + base URL; opens the WS at start).
public protocol SpeechSessionStarter: Sendable {
    /// `handshakeTimeout`: the wait budget before opened, from the same source as caps (delivered by the server),
    /// passed in by the caller after loading caps.
    func start(_ request: SpeechSessionRequest, handshakeTimeout: Duration) async throws -> any SpeechSessionClient
}

/// Session start error (domain shape). The infra adapter translates auth/HTTP/WS/parse errors into this type at the boundary.
public enum SpeechSessionStartError: LocalizedError, Sendable, Equatable {
    case server(code: String, message: String)   // server error frame (such as WS_CONFIG_INVALID)
    case connectionFailed                        // connection failed / still failed after WS 401 retry
    case handshakeTimeout                        // client-side handshake timeout fallback
    case closedBeforeOpened                      // wrapped up without opened ever arriving
    case connectionLost                          // stream ended unexpectedly
    case internalError                           // start frame encoding failure, etc.

    public var errorDescription: String? {
        switch self {
        case .server(let code, let message):
            return "[\(code)] \(message)"
        case .connectionFailed:
            return "Failed to establish the speech session."
        case .handshakeTimeout:
            return "Speech session handshake timed out."
        case .closedBeforeOpened:
            return "Speech session closed before it opened."
        case .connectionLost:
            return "Speech session connection was lost."
        case .internalError:
            return "Failed to encode the speech session start request."
        }
    }
}
