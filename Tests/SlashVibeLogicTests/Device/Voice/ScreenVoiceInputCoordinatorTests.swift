import Combine
import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure

@Suite(.serialized) @MainActor
struct ScreenVoiceInputCoordinatorTests {
    @Test(arguments: [PhysicalControlSourceKind.globalShortcut, .globalRightCommandKey, .onScreenButton])
    func ordinaryInputsKeepMainDelivery(_ source: PhysicalControlSourceKind) async throws {
        let f = Fixture()
        _ = f.device
        f.host.start()
        f.host.routePhysicalControlEvent(.init(source: source, kind: .pushToTalkPressed))
        try await wait { f.host.snapshot.state == .recording }
        f.host.routePhysicalControlEvent(.init(source: source, kind: .pushToTalkReleased))
        try await f.complete("ordinary")
        #expect(await f.foreground.snapshot() == ["ordinary"])
        #expect(f.capturer.captureCallCount == 1)
    }

    @Test(arguments: [VoiceTarget.focusedInput, .codexConversation(id: "A"), .unresolvedDetail])
    func everyScreenPageUsesMainContextAndPaste(_ target: VoiceTarget) async throws {
        let f = Fixture()
        f.host.start()
        var completion: VoiceSessionCompletion?
        let subscription = f.host.completionPublisher.sink { completion = $0 }
        defer { subscription.cancel() }
        f.device.handle(.pushToTalkPressed, target: target)
        try await wait { f.host.snapshot.state == .recording }
        try await wait { !f.starter.client.asrContexts.isEmpty }
        try await wait { await f.environment.ocrCalls == 1 }
        #expect(f.capturer.captureCallCount == 1)
        #expect(await f.environment.identityCalls == 1)
        #expect(await f.environment.axCalls == 1)
        #expect(f.starter.client.asrContexts == [["foreground AX"]])
        #expect(f.starter.startRequests.first?.sceneContext?.scene == .other)
        // Later page changes do not change the foreground target captured at start, nor trigger IPC delivery.
        f.device.handle(.pushToTalkReleased, target: .codexConversation(id: "B"))
        f.device.handle(.pushToTalkPressed, target: .codexConversation(id: "B"))
        try await f.complete("paste to captured input")
        #expect(await f.foreground.snapshot() == ["paste to captured input"])
        #expect(f.capturer.clearCallCount == 1)
        #expect(f.device.activeCaptureID == nil)
        #expect(f.device.voiceActivity == .idle)
        guard case .delivered(_, .pasted) = completion?.kind else {
            Issue.record("Physical-control dictation must finish with main's delivered state")
            return
        }
    }

    @Test func contextPrivacySwitchesStillApplyToPhysicalControls() async throws {
        let f = Fixture(contextEnabled: false)
        f.host.start()
        f.device.handle(.pushToTalkPressed, target: .codexConversation(id: "A"))
        try await wait { f.host.snapshot.state == .recording }
        #expect(await f.environment.axCalls == 0)
        #expect(await f.environment.ocrCalls == 0)
        #expect(f.starter.client.asrContexts.isEmpty)
        f.device.handle(.dismissSelected, target: .focusedInput)
        try await wait { f.host.snapshot.state == .idle }
    }

    @Test func deviceDisconnectRetainsOnlyItsOwnedCapture() async throws {
        let f = Fixture()
        f.host.start()
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        try await wait { f.host.snapshot.state == .recording }
        f.audio.emit(AudioChunk(data: Data(repeating: 0x33, count: 320), format: .deepgramLinear16, sequenceNumber: 0))
        f.device.reset()
        f.device.reset()
        try await wait { f.device.activeCaptureID == nil }
        #expect(f.host.snapshot.state == .failed)
        #expect(f.recorder.lastSession?.appendedBytes == 320)
        #expect(f.recorder.lastSession?.discarded == false)
        #expect(f.starter.client.finalizeCallCount == 0)
        f.host.cancelCaptureFromOverlay()
        try await wait { f.host.snapshot.state == .idle }
        #expect(f.device.activeCaptureID == nil)
        #expect(await f.foreground.snapshot().isEmpty)
        f.host.routePhysicalControlEvent(.init(source: .globalShortcut, kind: .pushToTalkPressed))
        try await wait { f.host.snapshot.state == .recording }
        f.device.reset()
        #expect(f.host.snapshot.state == .recording)
        f.host.cancelCaptureFromOverlay()
        try await wait { f.host.snapshot.state == .idle }
    }

    @Test func reconnectAndStaleReleaseDoNotRestartInterruptedCapture() async throws {
        let f = Fixture()
        f.host.start()
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        try await wait { f.host.snapshot.state == .recording }
        f.audio.emit(AudioChunk(data: Data(repeating: 0x33, count: 320), format: .deepgramLinear16, sequenceNumber: 0))
        f.device.reset()
        try await wait { f.device.activeCaptureID == nil }
        let oldClient = f.starter.client
        let oldAudio = f.recorder.lastSession
        f.device.handle(.pushToTalkReleased, target: .focusedInput)
        f.device.reset()
        #expect(f.starter.startRequests.count == 1)
        #expect(oldAudio?.finished == true)
        f.host.cancelCaptureFromOverlay()
        try await wait { f.host.snapshot.state == .idle }
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        try await wait { f.host.snapshot.state == .recording }
        oldClient.emit(.final(text: "old audio", secondPass: nil))
        oldClient.emit(.closed)
        // wait-exempt: a quiet period: late events from the replaced client do not disturb recording for 20 ms.
        for _ in 0..<20 where f.host.snapshot.state == .recording {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(f.host.snapshot.state == .recording)
        #expect(f.starter.startRequests.count == 2)
        #expect(await f.foreground.snapshot().isEmpty)
        #expect(f.enter.snapshot() == 0)
        f.device.handle(.dismissSelected, target: .focusedInput)
        try await wait { f.host.snapshot.state == .idle }
        #expect(f.recorder.lastSession?.discarded == true)
    }

    @Test func cancellationBeforeQueuedStartNeverOpensASR() async throws {
        let f = Fixture()
        f.host.start()
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        f.host.cancelCaptureFromOverlay()
        try await wait { f.device.activeCaptureID == nil }
        #expect(f.starter.startRequests.isEmpty)
        #expect(await f.foreground.snapshot().isEmpty)
    }

    @Test func pendingMainCaptureRejectsDeviceAndItsReleaseCannotStopMain() async throws {
        let f = Fixture()
        f.host.start()
        f.host.routePhysicalControlEvent(.init(source: .globalShortcut, kind: .pushToTalkPressed))
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        #expect(f.device.activeCaptureID == nil)
        f.device.handle(.pushToTalkReleased, target: .focusedInput)
        try await wait { f.host.snapshot.state == .recording }
        #expect(f.starter.startRequests.count == 1)
        f.host.cancelCaptureFromOverlay()
        try await wait { f.host.snapshot.state == .idle }
    }

    @Test func deviceLeaseRejectsOtherStartsAndMismatchedStops() async throws {
        let f = Fixture()
        f.host.start()
        let id = try f.host.beginCapture(source: .screen, delivery: .focusedInput) { _ in }
        #expect(throws: VoiceCaptureStartError.busy) {
            try f.host.beginCapture(source: .screen, delivery: .focusedInput) { _ in }
        }
        f.host.routePhysicalControlEvent(.init(source: .globalShortcut, kind: .pushToTalkPressed))
        f.host.routePhysicalControlEvent(.init(source: .globalShortcut, kind: .pushToTalkReleased))
        f.host.endCapture(id: UUID())
        try await wait { f.host.snapshot.state == .recording }
        #expect(f.starter.startRequests.count == 1)
        f.host.endCapture(id: id)
        try await f.complete("owned paste")
        #expect(await f.foreground.snapshot() == ["owned paste"])
        f.host.routePhysicalControlEvent(.init(source: .globalShortcut, kind: .pushToTalkPressed))
        try await wait { f.host.snapshot.state == .recording }
        f.host.cancelCapture(id: id)
        #expect(f.host.snapshot.state == .recording)
        f.host.cancelCaptureFromOverlay()
        try await wait { f.host.snapshot.state == .idle }
    }

    @Test func immediateRecordingToggleIsNotLostBeforeCaptureStarts() async throws {
        let f = Fixture()
        f.host.start()
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        f.device.handle(.pushToTalkReleased, target: .focusedInput)
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        try await f.complete("short gesture")
        #expect(await f.foreground.snapshot() == ["short gesture"])
        #expect(f.device.activeCaptureID == nil)
    }

    @Test func detailButtonsPreservePendingPasteWithoutSendingExtraForegroundKeys() async throws {
        let f = Fixture()
        f.host.start()
        f.device.handle(.pressSecondary, target: .codexConversation(id: "A"))
        #expect(f.enter.snapshot() == 0)
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        try await wait { f.host.snapshot.state == .recording }
        f.device.handle(.pushToTalkReleased, target: .codexConversation(id: "B"))
        f.device.handle(.pushToTalkPressed, target: .codexConversation(id: "B"))
        try await f.complete("paste me")
        f.device.handle(.pressSecondary, target: .codexConversation(id: "B"))
        f.device.handle(.pressSecondary, target: .codexConversation(id: "B"))
        #expect(f.enter.snapshot() == 1)
        #expect(await f.foreground.snapshot() == ["paste me"])
    }

    @Test(arguments: [false, true])
    func sendDoesNotEndRecordingInTapOrHoldMode(hold: Bool) async throws {
        let f = Fixture()
        f.host.start()
        f.device.handle(.pushToTalkPressed, target: .focusedInput)
        try await wait { f.host.snapshot.state == .recording }
        if hold {
            try await wait { await f.clock.requestedDurations.first == .milliseconds(400) }
            await f.clock.advanceFirst()
            try await wait { f.host.snapshot.pushToTalkMode == .hold }
        } else {
            f.device.handle(.pushToTalkReleased, target: .focusedInput)
            try await wait { f.host.snapshot.pushToTalkMode == .tap }
        }
        let captureID = try #require(f.device.activeCaptureID)

        f.device.handle(.pressSecondary, target: .focusedInput)
        f.device.handle(.pressPrimary, target: .focusedInput)
        // Give the existing asynchronous completion path a chance to run; do not only check the moment the key callback returns.
        // wait-exempt: a quiet period: send keys do not end recording for 30 ms.
        for _ in 0..<30 where f.host.snapshot.state == .recording {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(f.host.snapshot.state == .recording)
        #expect(f.device.activeCaptureID == captureID)
        #expect(f.enter.snapshot() == 0)
        #expect(await f.foreground.snapshot().isEmpty)

        if !hold { f.device.handle(.pushToTalkPressed, target: .focusedInput) }
        f.device.handle(.pushToTalkReleased, target: .focusedInput)
        try await f.complete("recording stopped by its own button")
        #expect(f.device.activeCaptureID == nil)
        #expect(f.enter.snapshot() == 0)
        f.device.handle(.pressSecondary, target: .focusedInput)
        #expect(f.enter.snapshot() == 1)
        #expect(await f.foreground.snapshot() == ["recording stopped by its own button"])
    }

    private func wait(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ predicate: @escaping @MainActor () async -> Bool
    ) async throws {
        try await awaitCondition(sourceLocation: sourceLocation, predicate)
    }

    @MainActor private final class Fixture {
        let starter = FreshSessionStarter()
        let audio = MockAudioInputSource()
        let recorder = MockDictationAudioRecorder()
        let foreground = MockTranscriptPublisher()
        let capturer = MockTranscriptTargetCapturer()
        let environment = EnvironmentSpy()
        let enter = MockReturnKeyPressCounter()
        let clock = ManualSleepClock()
        let contextEnabled: Bool

        init(contextEnabled: Bool = true) { self.contextEnabled = contextEnabled }

        lazy var host = VoiceSessionCoordinator(
            physicalControlSource: MockPhysicalControlEventSource(), audioInputSource: audio,
            speechSessionStarter: starter,
            capabilitiesProvider: MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities()),
            transcriptPublisher: foreground, transcriptTargetCapturer: capturer,
            settingsProvider: { [contextEnabled] in
                VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000,
                    useAXApplicationContext: contextEnabled, useScreenOCRContext: contextEnabled)
            },
            sceneEnvironmentCapturer: environment, screenLineCapturer: environment,
            sceneClassifier: DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider()),
            returnKeyHandler: { [enter] in enter.press() },
            usageStatsStore: TestUsageStatsStore(), audioRecorder: recorder, sleepClock: clock, minimumRecordingDuration: .zero
        )
        lazy var device = ScreenVoiceInputCoordinator(
            capture: host, voiceState: host,
            focusedInputHandler: { [unowned self] kind in
                host.routePhysicalControlEvent(.init(source: .screen, kind: kind))
            }
        )
        func complete(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            try await awaitCondition(sourceLocation: sourceLocation) { self.host.snapshot.state == .finalizing }
            starter.client.emit(.final(text: text, secondPass: nil))
            starter.client.emit(.closed)
            try await awaitCondition(sourceLocation: sourceLocation) { self.host.snapshot.state == .idle }
        }
    }
}

@MainActor private func awaitCondition(
    sourceLocation: SourceLocation = #_sourceLocation,
    _ predicate: @escaping @MainActor () async -> Bool
) async throws {
    try #require(
        await eventuallyHolds(sourceLocation: sourceLocation) { await predicate() },
        sourceLocation: sourceLocation
    )
}

actor EnvironmentSpy: SceneEnvironmentSource, HostScreenLineSource {
    var identityCalls = 0
    var axCalls = 0
    var ocrCalls = 0
    func captureAppIdentity(includeBrowserURL: Bool) async -> AppIdentity {
        identityCalls += 1
        return AppIdentity(bundleId: "test")
    }
    func captureScreenContext() async -> HostScreenTextContext? {
        axCalls += 1
        return HostScreenTextContext(lines: ["foreground AX"])
    }
    func captureLines() async -> HostScreenLinesCaptureResult {
        ocrCalls += 1
        return .captured(HostScreenLineSnapshot(lines: ["foreground OCR"], capturedAt: Date()))
    }
}

/// Each recording creates a new event stream; a closed test stream cannot be reused.
private final class FreshSessionStarter: SpeechSessionStarter, @unchecked Sendable {
    private let lock = NSLock()
    private var clients: [MockSpeechSessionClient] = []
    private var requests: [SpeechSessionRequest] = []
    var client: MockSpeechSessionClient { lock.withLock { clients.last! } }
    var startRequests: [SpeechSessionRequest] { lock.withLock { requests } }
    func start(_ request: SpeechSessionRequest, handshakeTimeout: Duration) async throws -> any SpeechSessionClient {
        lock.withLock {
            let client = MockSpeechSessionClient()
            clients.append(client)
            requests.append(request)
            return client
        }
    }
}
