import Combine
import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

@Suite(.serialized) @MainActor
struct VoiceUsagePersistenceSignalTests {
    @Test(arguments: [false, true])
    func successfulUsageSignalsOnlyAfterPersistenceSucceeds(writeFails: Bool) async throws {
        let store = DelayedUsageStore(writeFails: writeFails)
        let coordinator = makeCoordinator(store: store)
        var signals = 0
        let subscription = coordinator.usageDidPersistPublisher.sink { signals += 1 }
        defer { subscription.cancel() }
        coordinator.captureRunnerDidComplete(VoiceSessionCompletion(
            kind: .delivered(result: VoiceTranscriptResult(original: "hello", polished: "hello"), outcome: .pasted),
            startedAt: Date(), sessionDuration: 3, audio: nil
        ))
        try await wait { await store.writeStarted }
        #expect(signals == 0)
        await store.releaseWrite()
        try await wait { await store.writeFinished }
        if !writeFails { try await wait { signals == 1 } }
        try await Task.sleep(for: .milliseconds(20))
        #expect(signals == (writeFails ? 0 : 1))
        #expect(await store.writeCount == 1)
    }

    @Test(arguments: [VoiceSessionCompletion.Kind.cancelled, .failed(failure: .networkUnavailable), .discardedEmpty])
    func unsuccessfulSessionsDoNotPersistSuccessfulUsageOrEmit(_ kind: VoiceSessionCompletion.Kind) async throws {
        let store = DelayedUsageStore(writeFails: false)
        let coordinator = makeCoordinator(store: store)
        var signals = 0
        let subscription = coordinator.usageDidPersistPublisher.sink { signals += 1 }
        defer { subscription.cancel() }
        coordinator.captureRunnerDidComplete(VoiceSessionCompletion(kind: kind, startedAt: Date(), sessionDuration: 3, audio: nil))
        try await Task.sleep(for: .milliseconds(20))
        #expect(signals == 0)
        #expect(await store.writeCount == 0)
    }

    private func makeCoordinator(store: any UsageStatsStore) -> VoiceSessionCoordinator {
        VoiceSessionCoordinator(
            physicalControlSource: MockPhysicalControlEventSource(), audioInputSource: MockAudioInputSource(),
            speechSessionStarter: MockSpeechSessionStarter(),
            capabilitiesProvider: MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities()),
            transcriptPublisher: MockTranscriptPublisher(),
            settingsProvider: { VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000) },
            sceneClassifier: DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider()),
            usageStatsStore: store, sleepClock: ManualSleepClock()
        )
    }

    private func wait(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while await !predicate() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

actor DelayedUsageStore: UsageStatsStore {
    private let writeFails: Bool
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var writeStarted = false
    private(set) var writeFinished = false
    private(set) var writeCount = 0

    init(writeFails: Bool) { self.writeFails = writeFails }

    func recordVoiceSession(at: Date, duration: TimeInterval, wordCount: Int) async throws {
        writeCount += 1
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            writeStarted = true
        }
        writeFinished = true
        if writeFails { throw WriteError.failed }
    }

    func releaseWrite() {
        continuation?.resume()
        continuation = nil
    }

    func addTokenUsage(provider: String, at: Date, inputTokens: Int, outputTokens: Int, totalTokens: Int, promptCount: Int) async throws {}
    func monthlyStats(at: Date) async throws -> MonthlyUsageStats { MonthlyUsageStats() }
    private enum WriteError: Error { case failed }
}
