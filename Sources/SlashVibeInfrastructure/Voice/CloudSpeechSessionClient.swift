import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Cloud ASR WS session client (`URLSessionWebSocketTask` implementing `SpeechSessionClient`).
/// Events map 1:1 to server text frames; when the connection terminates abnormally it emits an `error(code:"transport")` event and then ends the stream,
/// and the state machine maps it to failure. A `.closed` event means the server wrapped up normally.
actor CloudSpeechSessionClient: SpeechSessionClient {
    let events: AsyncStream<SpeechEvent>

    private let task: URLSessionWebSocketTask
    private let continuation: AsyncStream<SpeechEvent>.Continuation
    /// The sessionId of the opened frame. opened is consumed during the starter's handshake wait and never enters the caller's
    /// event loop, so it is retained at yield time; nil = not yet opened.
    private var openedSessionID: String?

    init(task: URLSessionWebSocketTask) {
        self.task = task
        var captured: AsyncStream<SpeechEvent>.Continuation?
        self.events = AsyncStream { continuation in
            captured = continuation
        }
        self.continuation = captured!
        Task { await self.receiveLoop() }
    }

    func send(pcm: Data) async throws {
        try await task.send(.data(pcm))
    }

    func finalize() async throws {
        try await task.send(.string(#"{"type":"session.finalize"}"#))
    }

    func replaceSceneContext(with context: SceneContextPayload) async throws {
        let frame = try Self.contextPolishFrame(context)
        try await task.send(.string(frame))
    }

    func sendASRContext(lines: [String]) async throws {
        let frame = try Self.asrContextFrame(lines)
        try await task.send(.string(frame))
    }

    /// Outbound frame encoding (tested directly by wire tests, the single place for the type literal): context.polish
    /// (a misspelled type gets a fatal WS_UNKNOWN_TYPE rejection).
    /// JSONEncoder output is always valid UTF-8, so String(decoding:) cannot fail.
    static func contextPolishFrame(_ context: SceneContextPayload) throws -> String {
        let data = try JSONEncoder().encode(ContextPolishFramePayload(sceneContext: SceneContextFramePayload(context)))
        return String(decoding: data, as: UTF8.self)
    }

    /// Outbound frame encoding (tested directly by wire tests): context.asr, where the line array is the entire payload.
    static func asrContextFrame(_ lines: [String]) throws -> String {
        let data = try JSONEncoder().encode(ASRContextFramePayload(lines: lines))
        return String(decoding: data, as: UTF8.self)
    }

    func close() async {
        task.cancel(with: .goingAway, reason: nil)
        continuation.finish()
    }

    func serverSessionID() async -> String? {
        openedSessionID
    }

    private func receiveLoop() async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                switch message {
                case .data:
                    continue
                case .string(let text):
                    if let event = Self.decode(text) {
                        if case .opened(let sessionID) = event {
                            openedSessionID = sessionID
                        }
                        continuation.yield(event)
                        if event == .closed {
                            return
                        }
                    }
                @unknown default:
                    continue
                }
            } catch {
                if !Task.isCancelled {
                    continuation.yield(.error(
                        code: "transport",
                        message: error.localizedDescription,
                        fatal: true
                    ))
                }
                continuation.finish()
                return
            }
        }
        continuation.finish()
    }

    static func decode(_ text: String) -> SpeechEvent? {
        guard let data = text.data(using: .utf8),
              let frame = try? JSONDecoder().decode(WSFrame.self, from: data)
        else {
            // Server frame parse failure: a contract violation, terminate the session as an internal error.
            return .error(code: "internal", message: "malformed server frame", fatal: true)
        }

        switch frame.type {
        case "opened":
            return .opened(sessionID: frame.sessionId)
        case "speechStarted":
            return .speechStarted
        case "final":
            return .final(text: frame.text ?? "", secondPass: frame.secondPass)
        case "utteranceEnded":
            return .utteranceEnded
        case "polishDone":
            // status is a field the protocol always sends (the server's polishDoneMsg always sends it, with no old-server compatibility scenario);
            // a missing / unknown value = a contract violation, terminate the session as an internal error, with no silent fallback.
            guard let status = frame.status.flatMap(VoicePolishStatus.init) else {
                return .error(code: "internal", message: "polishDone missing or unknown status", fatal: true)
            }
            return .polishDone(
                polished: frame.polished ?? "",
                changed: frame.changed ?? false,
                status: status,
                errorCode: frame.errorCode
            )
        case "closed":
            return .closed
        case "error":
            return .error(code: frame.code ?? "", message: frame.message ?? "", fatal: frame.fatal ?? false)
        default:
            // Unknown frame type: forward compatible, ignored.
            return nil
        }
    }
}

/// context.polish frame (corresponds one-to-one with contextPolishMsg in server ws/protocol.go):
/// the channel is dedicated to polish.
private struct ContextPolishFramePayload: Encodable {
    let type: String = "context.polish"
    let sceneContext: SceneContextFramePayload
}

/// context.asr frame (corresponds one-to-one with asrContextMsg in server ws/protocol.go):
/// the ASR context lines are the sole raw material of the second-pass engine's context.text, with a minimal shape -- the line array is the entire payload.
private struct ASRContextFramePayload: Encodable {
    let type: String = "context.asr"
    let lines: [String]
}

private struct WSFrame: Decodable {
    let type: String
    let sessionId: String?
    let text: String?
    /// Second-pass conclusion (whole-session semantics): used/missed/engine_error/short_bypass; nil = the second pass
    /// was not triggered (context.asr not received / empty result after word-extraction failure timeout / second pass not enabled), and the client attributes it using what it knows itself.
    let secondPass: String?
    let polished: String?
    let changed: Bool?
    let status: String?
    /// Failure reason code (timeout/upstream/no_choices/finalize_fallback); omitted as nil when status=ok.
    let errorCode: String?
    let code: String?
    let message: String?
    let fatal: Bool?
}
