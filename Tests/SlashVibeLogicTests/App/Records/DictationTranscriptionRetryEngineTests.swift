import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

@Suite("DictationTranscriptionRetryEngine")
struct DictationTranscriptionRetryEngineTests {
    /// Success matrix: polish on (the sessionId handed out at open comes back with the result, the sample rate follows the recording's actual value)
    /// and polish off (fall back to the original text, no sessionId).
    @Test(arguments: [false, true])
    func successfulTranscriptionReturnsResult(polishEnabled: Bool) async throws {
        let starter = MockSpeechSessionStarter()
        let settings = VoiceInputSettings(polishEnabled: polishEnabled, language: nil, sampleRate: 16_000)
        let engine = makeEngine(starter: starter, settings: settings)
        let sampleRate = polishEnabled ? 48_000 : 16_000
        let byteCount = polishEnabled ? 3_200 : 1_600

        let task = Task {
            try await engine.transcribe(pcm: makePCM(byteCount: byteCount), sampleRate: sampleRate)
        }
        if polishEnabled {
            starter.client.emit(.opened(sessionID: "retry-session"))
            starter.client.emit(.final(text: "Original", secondPass: nil))
            starter.client.emit(.polishDone(polished: "Polished", changed: true, status: .ok, errorCode: nil))
        } else {
            starter.client.emit(.final(text: "raw only", secondPass: nil))
        }
        starter.client.emit(.closed)

        let result = try await task.value
        #expect(starter.startRequests.first?.sampleRate == sampleRate)
        #expect((starter.startRequests.first?.polish != nil) == polishEnabled)
        #expect(starter.client.sentPCM.reduce(0) { $0 + $1.count } == byteCount)
        #expect(starter.client.finalizeCallCount == 1)
        if polishEnabled {
            #expect(result.original == "Original")
            #expect(result.polished == "Polished")
            #expect(result.polishChanged == true)
            #expect(result.polishStatus == .ok)
            #expect(result.serverSessionID == "retry-session")
        } else {
            #expect(result.original == "raw only")
            #expect(result.polished == "raw only")
            #expect(result.polishChanged == nil)
            #expect(result.serverSessionID == nil)
        }
    }

    @Test
    func fatalServerErrorThrowsSpeechFailure() async throws {
        let starter = MockSpeechSessionStarter()
        let engine = makeEngine(starter: starter)

        let task = Task {
            try await engine.transcribe(pcm: makePCM(byteCount: 3_200), sampleRate: 16_000)
        }
        starter.client.emit(.error(code: "WS_CONFIG_INVALID", message: "bad config", fatal: true))

        await #expect(throws: DictationTranscriptionRetryError.speech(.server(code: "WS_CONFIG_INVALID", message: "bad config"))) {
            try await task.value
        }
        #expect(starter.client.closeCallCount == 1)
    }

    @Test
    func startFailureMapsToConnectionFailed() async throws {
        let starter = MockSpeechSessionStarter(startError: SpeechSessionStartError.connectionFailed)
        let engine = makeEngine(starter: starter)

        await #expect(throws: DictationTranscriptionRetryError.speech(.connectionFailed)) {
            try await engine.transcribe(pcm: makePCM(byteCount: 3_200), sampleRate: 16_000)
        }
    }

}

// MARK: - Helpers

private func makeEngine(
    starter: MockSpeechSessionStarter,
    capabilities: SpeechCapabilities = TestFixtures.speechCapabilities(),
    capabilitiesError: Error? = nil,
    settings: VoiceInputSettings = VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000)
) -> DictationTranscriptionRetryEngine {
    DictationTranscriptionRetryEngine(
        speechSessionStarter: starter,
        capabilitiesProvider: MockCapabilitiesProvider(capabilities: capabilities, error: capabilitiesError),
        settingsProvider: { settings },
        hotWordsProvider: { [] },
        sleepClock: ManualSleepClock(),
        chunkInterval: nil
    )
}

private func makePCM(byteCount: Int) -> Data {
    Data((0..<byteCount).map { UInt8(truncatingIfNeeded: $0 * 13) })
}
