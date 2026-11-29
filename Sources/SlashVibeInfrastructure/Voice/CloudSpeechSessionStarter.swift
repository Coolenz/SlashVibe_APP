import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Opens `/v1/speech/ws` (Bearer + 401 automatic refresh retry), sends `session.start`,
/// and returns a usable session client after `opened`. Transport connection is bounded by `connectTimeout` (2.5s,
/// no retry at the deadline); the wait before opened is bounded by the `handshakeTimeout` passed in with each `start`
/// (same source as caps, delivered by the server).
public struct CloudSpeechSessionStarter: SpeechSessionStarter {
    private let endpoint: URL
    private let authenticatedSession: AuthenticatedURLSession
    private let urlSession: URLSession
    /// Transport-layer connection budget: send does not return until the WS upgrade (TCP+TLS+HTTP 101) completes, so this serves as the
    /// observable boundary of the connection; at the deadline it is judged a dead end, with no retry. The wait before opened is covered separately by start's
    /// handshakeTimeout (server side is slow, including connecting to the ASR upstream).
    /// docs/modules/VoiceInput/capture-settlement.md"Timeout budget".
    private let connectTimeout: Duration

    public init(
        endpoint: URL,
        authenticatedSession: AuthenticatedURLSession,
        urlSession: URLSession = .shared,
        connectTimeout: Duration = .milliseconds(2500)
    ) {
        self.endpoint = endpoint
        self.authenticatedSession = authenticatedSession
        self.urlSession = urlSession
        self.connectTimeout = connectTimeout
    }

    public func start(_ request: SpeechSessionRequest, handshakeTimeout: Duration) async throws -> any SpeechSessionClient {
        let client = try await openAndSendStart(request)
        let opened = try await waitForOpened(client, handshakeTimeout: handshakeTimeout)
        return opened
    }

    private func openAndSendStart(_ request: SpeechSessionRequest) async throws -> CloudSpeechSessionClient {
        let webSocketTask: URLSessionWebSocketTask
        do {
            var captured: URLSessionWebSocketTask?
            try await authenticatedSession.openWebSocketHandshake(
                url: endpoint,
                urlSession: urlSession
            ) { handshakeRequest, handshakeSession in
                let task = handshakeSession.webSocketTask(with: handshakeRequest)
                task.resume()
                captured = task
            }
            guard let task = captured else {
                throw SpeechSessionStartError.connectionLost
            }
            webSocketTask = task
        } catch let error as AuthTokenError {
            // Auth domain errors are not folded into connectionFailed; the runner maps them to the sign-in prompt or an internal refresh failure
            throw error
        } catch {
            // Keep the transport-layer root cause (HTTP status / CFNetwork error) before folding, otherwise only a generic connectionFailed remains
            SlashVibeLog.log(
                "speech ws handshake failed: \(error.localizedDescription)",
                category: .voice,
                level: .error
            )
            throw SpeechSessionStartError.connectionFailed
        }

        do {
            let frame = try Self.startFrame(for: request)
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await webSocketTask.send(.string(frame)) }
                group.addTask {
                    try await Task.sleep(for: connectTimeout)
                    throw SpeechSessionStartError.connectionFailed
                }
                defer { group.cancelAll() }
                try await group.next()
            }
            return CloudSpeechSessionClient(task: webSocketTask)
        } catch let error as SpeechSessionStartError {
            webSocketTask.cancel(with: .abnormalClosure, reason: nil)
            SlashVibeLog.log(
                "speech ws connect timed out after \(connectTimeout)",
                category: .voice,
                level: .error
            )
            throw error
        } catch {
            webSocketTask.cancel(with: .abnormalClosure, reason: nil)
            throw SpeechSessionStartError.internalError
        }
    }

    private func waitForOpened(_ client: CloudSpeechSessionClient, handshakeTimeout: Duration) async throws -> any SpeechSessionClient {
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await event in client.events {
                        switch event {
                        case .opened(_):
                            return
                        case .error(let code, let message, _):
                            throw Self.mapStartError(code: code, message: message)
                        case .closed, .final, .polishDone(_, _, _, _), .speechStarted, .utteranceEnded:
                            throw SpeechSessionStartError.closedBeforeOpened
                        }
                    }
                    throw SpeechSessionStartError.connectionLost
                }
                group.addTask {
                    try await Task.sleep(for: handshakeTimeout)
                    await client.close()
                    throw SpeechSessionStartError.handshakeTimeout
                }

                defer { group.cancelAll() }
                do {
                    try await group.next()
                } catch {
                    await client.close()
                    throw error
                }
                return client
            }
        } onCancel: {
            Task { await client.close() }
        }
    }

    private static func mapStartError(code: String, message: String) -> SpeechSessionStartError {
        switch code {
        case "transport":
            return .connectionFailed
        case "internal":
            return .internalError
        default:
            return .server(code: code, message: message)
        }
    }

    static func startFrame(for request: SpeechSessionRequest) throws -> String {
        let payload = StartFramePayload(
            model: request.model,
            sampleRate: request.sampleRate,
            language: request.language,
            hotWords: request.hotWords,
            asrContextPlanned: request.asrContextPlanned ? true : nil,
            polish: request.polish.map {
                PolishFramePayload(
                    provider: $0.provider,
                    model: $0.model,
                    styleLevel: $0.styleLevel.map(\.rawValue),
                    sceneContext: request.sceneContext.map(SceneContextFramePayload.init)
                )
            }
        )
        let data = try JSONEncoder().encode(payload)
        guard let string = String(data: data, encoding: .utf8) else {
            throw SpeechSessionStartError.internalError
        }
        return string
    }
}

private struct StartFramePayload: Encodable {
    let type: String = "session.start"
    let model: String
    let sampleRate: Int
    let language: String?
    let hotWords: [String]
    /// Second-pass resource negotiation: when nil (= false) the whole key is omitted, which means the server default "do not wait for lines, do not accumulate audio".
    let asrContextPlanned: Bool?
    /// When nil the whole key is omitted -- on the wire polish is an object (not a boolean), and `"polish":false` would be rejected by server decoding.
    let polish: PolishFramePayload?
}

/// The on-wire `polish` object (corresponds one-to-one with polishMsg in server ws/protocol.go):
/// the object's presence = polish on; sceneContext is nested here, so there is no expressible state of "scene polish on but polish off".
/// The word-extraction choice is not sent up: the server falls back to the first item of the caps word-extraction list.
/// `contextTrace` is not expressed in the request -- diagnostic return is decided by a server environment switch (Diagnostics.
/// ContextTrace).
/// `styleLevel` is session-level configuration of the polish layer (frozen by the server at handshake; nil = the formal key is omitted).
private struct PolishFramePayload: Encodable {
    let provider: String
    let model: String
    let styleLevel: String?
    let sceneContext: SceneContextFramePayload?
}

/// The on-wire `polish.sceneContext` field (corresponds one-to-one with sceneContextMsg in server ws/protocol.go, all optional).
/// screenLines is the only on-wire screen field (complete screen lines with decoration stripped, the index is the line number),
/// candidate terms are derived by the server; the protocol has no textbox field, and axContentText is used only locally by the client and not sent up.
/// Pure capture data -- styleLevel is in the polish layer (session-level configuration), and a context.polish snapshot replacement cannot touch the level.
struct SceneContextFramePayload: Encodable {
    let scene: String
    let appName: String?
    let screenLines: [String]?

    init(_ payload: SceneContextPayload) {
        scene = payload.scene.rawValue
        appName = payload.appName
        screenLines = payload.screenLines
    }
}
