import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

@Suite(.serialized) @MainActor
struct ASRContextFallbackBudgetTests {
    @Test(arguments: [100, 2_200, 2_800])
    func defaultBudgetDropsLateOCRForASRButPreservesPolishContext(_ delayMilliseconds: Int) async throws {
        let starter = MockSpeechSessionStarter()
        let capture = DeferredOCR()
        let delegate = MockVoiceSessionRunnerDelegate()
        // Omit the budget argument to exercise the production default, not the test helper's override.
        let runner = VoiceCaptureSessionRunner(
            audioInputSource: MockAudioInputSource(), speechSessionStarter: starter,
            capabilitiesProvider: MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities()),
            transcriptPublisher: MockTranscriptPublisher(), transcriptTargetCapturer: MockTranscriptTargetCapturer(),
            settingsProvider: { VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000,
                useAXApplicationContext: false, useScreenOCRContext: true) },
            sceneEnvironmentCapturer: EmptyAXEnvironment(), screenLineCapturer: capture,
            sceneClassifier: DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider()),
            sleepClock: ManualSleepClock(), minimumRecordingDuration: .zero, delegate: delegate
        )
        await runner.handleKeyDown(source: .onScreenButton)
        try await wait {
            let waiting = await capture.isWaiting
            return waiting && delegate.lastSnapshot?.state == .recording
        }
        try await Task.sleep(for: .milliseconds(delayMilliseconds))
        await capture.resolve()
        try await wait { starter.client.contextUpdates.count == 1 }
        #expect(starter.client.contextUpdates.first?.screenLines == ["screen context"])
        if delayMilliseconds < 2_500 {
            try await wait { starter.client.asrContexts == [["screen context"]] }
        } else {
            #expect(starter.client.asrContexts.isEmpty)
        }
        await runner.cancel()
    }

    private func wait(_ predicate: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while await !predicate() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

actor DeferredOCR: HostScreenLineSource {
    private var continuation: CheckedContinuation<HostScreenLinesCaptureResult, Never>?
    var isWaiting: Bool { continuation != nil }
    func captureLines() async -> HostScreenLinesCaptureResult {
        await withCheckedContinuation { continuation = $0 }
    }
    func resolve() {
        continuation?.resume(returning: .captured(HostScreenLineSnapshot(lines: ["screen context"], capturedAt: Date())))
        continuation = nil
    }
}

private struct EmptyAXEnvironment: SceneEnvironmentSource {
    func captureAppIdentity(includeBrowserURL: Bool) async -> AppIdentity { AppIdentity(bundleId: "test") }
    func captureScreenContext() async -> HostScreenTextContext? { nil }
}
