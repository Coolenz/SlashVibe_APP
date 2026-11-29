import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// One-shot transcription retry error.
public enum DictationTranscriptionRetryError: Error, Sendable, Equatable {
    /// The session ended normally but has no valid text (the expected result of retrying audio of the "no speech detected" kind).
    case emptyTranscript
    /// Watchdog timeout (the session did not wrap up within maxSession + settle).
    case timeout
    /// Transcription pipeline failure (mapped to the domain SpeechFailure, presented to the user uniformly as "retry still unsuccessful").
    case speech(SpeechFailure)
}

/// Manual retry engine for failed records: rebuilds one ASR session from the retained PCM (including polish, per current settings).
/// Does not go through `VoiceCaptureSessionRunner` -- a retry has no PTT / overlay / target capture / paste semantics;
/// the delivery action (update the record + copy to clipboard) is decided by the caller.
public final class DictationTranscriptionRetryEngine: DictationTranscriptionRetrier, Sendable {
    private let speechSessionStarter: any SpeechSessionStarter
    private let capabilitiesProvider: any SpeechCapabilitiesSource
    private let settingsProvider: @Sendable () -> VoiceInputSettings
    private let hotWordsProvider: @Sendable () async -> [String]
    private let sleepClock: any SleepClock
    private let logHandler: @Sendable (String, LogLevel) -> Void
    /// Replay chunk bytes (s16le mono: 3200B ~ 100ms @16k).
    private let chunkByteCount: Int
    /// Interval between sending adjacent chunks, to avoid flooding the server buffer instantly; nil = unlimited (tests).
    private let chunkInterval: Duration?

    public init(
        speechSessionStarter: any SpeechSessionStarter,
        capabilitiesProvider: any SpeechCapabilitiesSource,
        settingsProvider: @escaping @Sendable () -> VoiceInputSettings,
        hotWordsProvider: @escaping @Sendable () async -> [String],
        sleepClock: any SleepClock = ContinuousSleepClock(),
        chunkByteCount: Int = 3_200,
        chunkInterval: Duration? = .milliseconds(25),
        logHandler: @escaping @Sendable (String, LogLevel) -> Void = { _, _ in }
    ) {
        self.speechSessionStarter = speechSessionStarter
        self.capabilitiesProvider = capabilitiesProvider
        self.settingsProvider = settingsProvider
        self.hotWordsProvider = hotWordsProvider
        self.sleepClock = sleepClock
        self.chunkByteCount = chunkByteCount
        self.chunkInterval = chunkInterval
        self.logHandler = logHandler
    }

    public func transcribe(pcm: Data, sampleRate: Int) async throws -> VoiceTranscriptResult {
        do {
            let caps = try await capabilitiesProvider.load()
            var request = SpeechSessionRequestBuilder.makeRequest(
                caps: caps,
                settings: settingsProvider(),
                hotWords: await hotWordsProvider()
            )
            // The sample rate follows the actual value of the recording (the user may have changed settings); session.start must match the PCM
            request.sampleRate = sampleRate

            let client = try await speechSessionStarter.start(request, handshakeTimeout: caps.timeouts.handshake)
            // opened (including sessionId) was already consumed by the starter's handshake wait; read it from the client.
            let serverSessionID = await client.serverSessionID()

            // Watchdog: a retry does not rely on the user as a fallback, so a timeout must end itself
            let deadline = caps.timeouts.maxSession + caps.timeouts.finalizeSettle
            let sessionTask = Task {
                try await runSession(client: client, pcm: pcm, serverSessionID: serverSessionID)
            }
            let watchdogTask = Task { [sleepClock] in
                try? await sleepClock.sleep(for: deadline)
                sessionTask.cancel()
            }
            defer { watchdogTask.cancel() }

            logHandler("dictation retry started bytes=\(pcm.count) sampleRate=\(sampleRate) sessionId=\(serverSessionID ?? "-")", .info)
            do {
                let result = try await sessionTask.value
                logHandler(
                    "dictation retry delivered sessionId=\(result.serverSessionID ?? serverSessionID ?? "-") chars=\(result.polished.count) polish=\(result.polishStatus?.rawValue ?? "off")",
                    .info
                )
                return result
            } catch {
                await client.close()
                logHandler("dictation retry failed sessionId=\(serverSessionID ?? "-") error=\(Self.map(error))", .error)
                throw error
            }
        } catch {
            throw Self.map(error)
        }
    }

    // MARK: - Internal

    private func runSession(client: any SpeechSessionClient, pcm: Data, serverSessionID initialServerSessionID: String?) async throws -> VoiceTranscriptResult {
        var serverSessionID = initialServerSessionID
        // The retry session's second-pass conclusion (final frame captured, returned with the result to overwrite the record)
        var lastSecondPass: String?
        var offset = 0
        while offset < pcm.count {
            if Task.isCancelled { throw CancellationError() }
            let end = min(offset + chunkByteCount, pcm.count)
            try await client.send(pcm: pcm.subdata(in: offset..<end))
            offset = end
            if let chunkInterval {
                try? await sleepClock.sleep(for: chunkInterval)
            }
        }
        try await client.finalize()

        var finalText = ""
        var polishedText: String?
        var polishChanged: Bool?
        var polishStatus: VoicePolishStatus?
        for await event in client.events {
            if Task.isCancelled { throw CancellationError() }
            switch event {
            case .opened(let sessionID):
                if let sessionID {
                    serverSessionID = sessionID
                }
            case .speechStarted, .utteranceEnded:
                break
            case .final(let text, let secondPass):
                finalText = finalText.isEmpty ? text : finalText + " " + text
                lastSecondPass = secondPass
            case .polishDone(let polished, let changed, let status, _):
                polishedText = polished
                polishChanged = changed
                polishStatus = status
            case .error(let code, let message, let fatal):
                if fatal {
                    throw DictationTranscriptionRetryError.speech(.server(code: code, message: message))
                }
            case .closed:
                let original = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !original.isEmpty else {
                    throw DictationTranscriptionRetryError.emptyTranscript
                }
                let polished = polishedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? original
                return VoiceTranscriptResult(
                    original: original,
                    polished: polished,
                    polishChanged: polishChanged,
                    polishStatus: polishStatus,
                    serverSessionID: serverSessionID,
                    secondPass: lastSecondPass
                )
            }
        }

        // The stream ended without closed: the transport disconnected or the watchdog cancelled
        if Task.isCancelled { throw CancellationError() }
        throw DictationTranscriptionRetryError.speech(.connectionFailed)
    }

    private static func map(_ error: Error) -> DictationTranscriptionRetryError {
        if let retryError = error as? DictationTranscriptionRetryError {
            return retryError
        }
        if error is CancellationError {
            return .timeout
        }
        if let startError = error as? SpeechSessionStartError {
            switch startError {
            case .server(let code, let message):
                return .speech(.server(code: code, message: message))
            default:
                return .speech(.connectionFailed)
            }
        }
        if let capabilitiesError = error as? SpeechCapabilitiesError {
            switch capabilitiesError {
            case .server(let code, let message):
                return .speech(.server(code: code, message: message))
            case .invalidResponse:
                return .speech(.internalError)
            }
        }
        if error is AuthTokenError {
            return .speech(.server(code: "AUTH_UNAUTHORIZED", message: "login required"))
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return .speech(.networkUnavailable)
            default:
                return .speech(.connectionFailed)
            }
        }
        return .speech(.internalError)
    }
}
