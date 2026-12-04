import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

/// The phase matrix keeps only the phase entries/exits not covered by `VoiceCaptureSessionRunnerTests`: at least one cell per phase;
/// other triggers whose terminal state and effect are already pinned by the runner suite are not repeated cell by cell.
@Suite("VoiceCaptureSessionTransitionMatrix", .serialized)
@MainActor
struct VoiceCaptureSessionTransitionMatrixTests {

    // MARK: - idle

    @Test func idle_keyDownBoard_transitionsToPreparing() async throws {
        let h = makeIdleHarness()
        let snapshotsBefore = h.delegate.snapshots.count

        await h.runner.handleKeyDown(source: .screen)
        try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .preparing }

        #expect(h.delegate.snapshots.count == snapshotsBefore + 1)
        #expect(h.delegate.snapshots.last?.state == .preparing)
        #expect(h.delegate.snapshots.last?.pushToTalkMode == nil)
        #expect(h.delegate.completions.isEmpty)
        await h.runner.cancel()
    }

    @Test func idle_keyUpIsNoop() async throws {
        let h = makeIdleHarness()
        let snapshotsBefore = h.delegate.snapshots.count

        await h.runner.handleKeyUp()

        #expect(h.delegate.snapshots.count == snapshotsBefore)
        #expect(h.delegate.completions.isEmpty)
        #expect(h.delegate.lastSnapshot == nil)
    }

    // MARK: - preparing: external events

    /// keyUp while the latch is undecided → tap (recording continues, waiting for the next key down to end); hold already decided → wrap up immediately.
    /// The hold wrap-up still completes the handshake, drain and finalize in the background, but does not publish a fake recording.
    @Test(arguments: [false, true])
    func preparing_keyUp_latchesTapOrFinalizesHold(isHold: Bool) async throws {
        let h = try await makePreparingHarness(source: .screen)
        if isHold {
            try await advanceFirstSleep(h.clock)
            try await eventuallyMatrix { h.delegate.lastSnapshot?.pushToTalkMode == .hold }
        }
        let snapshotsBefore = h.delegate.snapshots.count

        await h.runner.handleKeyUp()

        #expect(h.delegate.snapshots.count == snapshotsBefore + 1)
        #expect(h.delegate.completions.isEmpty)

        if isHold {
            #expect(h.delegate.lastSnapshot?.state == .finalizing)
            #expect(h.delegate.lastSnapshot?.pushToTalkMode == .hold)
            #expect(h.audio.stopCallCount == 1)

            h.capturer?.release()
            try await eventuallyMatrix { h.starter?.client.finalizeCallCount == 1 }
            #expect(h.delegate.snapshots.dropFirst(snapshotsBefore).map(\.state) == [.finalizing])
            #expect(h.audio.stopCallCount == 1)
        } else {
            #expect(h.delegate.lastSnapshot?.state == .preparing)
            #expect(h.delegate.lastSnapshot?.pushToTalkMode == .tap)
        }
        await h.runner.cancel()
    }

    /// Cancel (overlay ×): discard the audio and return to idle, emitting one completion with an empty outcome; same semantics for preparing and recording.
    @Test(arguments: [OverlayCancelPhase.preparing, .recording])
    func overlayCancel_returnsToIdleWithNilCompletion(phase: OverlayCancelPhase) async throws {
        let h: MatrixHarness
        switch phase {
        case .preparing: h = try await makePreparingHarness(source: .onScreenButton)
        case .recording: h = try await makeRecordingHarness(source: .onScreenButton)
        }

        await h.runner.cancel()

        #expect(h.delegate.lastSnapshot?.state == .idle)
        #expect(h.delegate.lastSnapshot?.pushToTalkMode == nil)
        #expect(h.delegate.completions.count == 1)
        #expect(h.delegate.completions.last?.failure == nil)
        #expect(h.delegate.completions.last?.result == nil)
        #expect(h.delegate.completions.last?.outcome == nil)
    }

    // MARK: - connecting

    @Test func connecting_sessionStartedFlagFalse_commitsRecordingAndStartsPump() async throws {
        let h = try await makeConnectingHarness(source: .onScreenButton)
        let snapshotsBefore = h.delegate.snapshots.count

        h.blockingStarter?.release()

        try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .recording }
        #expect(h.delegate.snapshots.count == snapshotsBefore + 1)
        #expect(h.delegate.snapshots.last?.state == .recording)
        #expect(h.delegate.completions.isEmpty)
        #expect(h.blockingStarter?.callCount == 1)
        await h.runner.cancel()
    }

    @Test func connecting_sessionStartedAfterStop_finalizesWithoutRecordingBounce() async throws {
        let h = try await makeConnectingHarness(source: .onScreenButton)
        let snapshotsBefore = h.delegate.snapshots.count

        await h.runner.requestEnd() // Stopping goes straight into finalizing (endRequestedBeforeReady = true)

        #expect(h.delegate.lastSnapshot?.state == .finalizing)
        h.blockingStarter?.release()

        try await eventuallyMatrix { h.blockingStarter?.client.finalizeCallCount == 1 }
        #expect(h.delegate.snapshots.dropFirst(snapshotsBefore).map(\.state) == [.finalizing])
        #expect(h.delegate.completions.isEmpty)
        await h.runner.cancel()
    }

    // MARK: - recording

    @Test func recording_keyUpScreenPushToTalkNil_setsTapUntilNextKeyDown() async throws {
        let h = try await makeRecordingHarness(source: .screen)
        let snapshotsBefore = h.delegate.snapshots.count

        await h.runner.handleKeyUp()

        #expect(h.delegate.snapshots.count == snapshotsBefore + 1)
        #expect(h.delegate.lastSnapshot?.state == .recording)
        #expect(h.delegate.lastSnapshot?.pushToTalkMode == .tap)

        await h.runner.handleKeyDown(source: .screen)
        try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .finalizing }
        #expect(h.starter?.client.finalizeCallCount == 1)
        await h.runner.cancel()
    }

    @Test func recording_maxSessionDeadline_finalizesGracefully() async throws {
        let h = try await makeRecordingHarness(source: .onScreenButton)

        try await advanceFirstSleep(h.clock)

        try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .finalizing }
        #expect(h.delegate.lastSnapshot?.state == .finalizing)
        #expect(h.delegate.completions.isEmpty)
        await h.runner.cancel()
    }

    @Test func recording_serverClosed_marksRecognitionInterrupted_settlesAtStopWithoutPaste() async throws {
        let recorder = MockDictationAudioRecorder()
        let h = try await makeRecordingHarness(source: .onScreenButton, audioRecorder: recorder)

        h.starter?.client.emit(.final(text: "first half", secondPass: nil))
        h.audio.emit(AudioChunk(data: Data(repeating: 0x22, count: 3_200), format: .deepgramLinear16, sequenceNumber: 1))
        h.starter?.client.emit(.closed)

        // closed only marks: no interrupt, no prompt, no settlement
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.delegate.lastSnapshot?.state == .recording)
        #expect(h.delegate.completions.isEmpty)

        // User stop: recognition-interrupted outcome — no text pasted, the first-half text and the full recording are archived
        await h.runner.requestEnd()
        try await eventuallyMatrix { h.delegate.completions.count == 1 }
        guard case .recognitionInterrupted(let partial)? = h.delegate.completions.last?.kind else {
            Issue.record("expected recognitionInterrupted, got \(String(describing: h.delegate.completions.last?.kind))")
            return
        }
        #expect(partial?.original == "first half")
        #expect(h.delegate.completions.last?.audio != nil)
        #expect(h.delegate.lastSnapshot?.userMessage?.key == "voice.error.recordingSaved")
        let published = await h.publisher.snapshot()
        #expect(published.isEmpty)
    }

    // MARK: - finalizing

    @Test func finalizing_settleTimeout_failsWithFinalizeTimeout() async throws {
        let h = try await makeFinalizingHarness(source: .onScreenButton)

        try await advanceFirstSleep(h.clock)

        try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .failed }
        #expect(h.delegate.lastSnapshot?.state == .failed)
        // The copy points to a recognition timeout; diagnostics split by case: finalizing never receiving a close = finalizeTimeout
        #expect(h.delegate.snapshots.last?.userMessage?.key == "voice.error.internal")
        #expect(h.delegate.completions.count == 1)
        #expect(h.delegate.completions.last?.failure == .finalizeTimeout)
    }

    // MARK: - failed

    @Test func failed_keyDownBoard_retriesFromPreparing() async throws {
        let h = try await makeFailedHarness()
        h.audio.permissionStatus = .granted
        let completionsBefore = h.delegate.completions.count

        await h.runner.handleKeyDown(source: .screen)

        try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .recording }
        #expect(h.delegate.lastSnapshot?.state == .recording)
        #expect(h.delegate.completions.count == completionsBefore)
        await h.runner.cancel()
    }

    /// failed exit: explicit cancel (no second completion is emitted) has the same semantics as recovery timeout — back to idle, no settlement.
    @Test(arguments: [FailedExit.dismiss, .recoveryTimeout])
    func failed_exitWithoutSecondCompletion_returnsToIdle(exit: FailedExit) async throws {
        let h = try await makeFailedHarness()
        let completionsBefore = h.delegate.completions.count

        switch exit {
        case .dismiss:
            await h.runner.cancel()
        case .recoveryTimeout:
            try await advanceFirstSleep(h.clock)
            try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .idle }
        }

        #expect(h.delegate.lastSnapshot?.state == .idle)
        #expect(h.delegate.lastSnapshot?.pushToTalkMode == nil)
        #expect(h.delegate.completions.count == completionsBefore)
    }
}

// MARK: - Test doubles

/// A SpeechSessionStarter test double that blocks on `start`, used to stay stably in connecting.
final class BlockingSpeechSessionStarter: SpeechSessionStarter, @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<any SpeechSessionClient, Error>] = []
    private var startCallCount = 0
    let client = MockSpeechSessionClient()

    var callCount: Int {
        lock.withLock { startCallCount }
    }

    func start(_ request: SpeechSessionRequest, handshakeTimeout: Duration) async throws -> any SpeechSessionClient {
        lock.withLock { startCallCount += 1 }
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiters.append(continuation) }
        }
    }

    func release() {
        let waiters = lock.withLock {
            let waiters = self.waiters
            self.waiters.removeAll()
            return waiters
        }
        waiters.forEach { $0.resume(returning: client) }
    }
}

@MainActor
final class MatrixHarness {
    let runner: VoiceCaptureSessionRunner
    let starter: MockSpeechSessionStarter?
    let blockingStarter: BlockingSpeechSessionStarter?
    let audio: MockAudioInputSource
    let clock: ManualSleepClock
    let delegate: MockVoiceSessionRunnerDelegate
    let publisher: MockTranscriptPublisher
    let capturer: BlockingTranscriptTargetCapturer?

    init(
        runner: VoiceCaptureSessionRunner,
        starter: MockSpeechSessionStarter?,
        blockingStarter: BlockingSpeechSessionStarter?,
        audio: MockAudioInputSource,
        clock: ManualSleepClock,
        delegate: MockVoiceSessionRunnerDelegate,
        publisher: MockTranscriptPublisher,
        capturer: BlockingTranscriptTargetCapturer?
    ) {
        self.runner = runner
        self.starter = starter
        self.blockingStarter = blockingStarter
        self.audio = audio
        self.clock = clock
        self.delegate = delegate
        self.publisher = publisher
        self.capturer = capturer
    }
}

/// The phase a cancel entry starts from (the two phases share semantics and differ only in harness construction).
enum OverlayCancelPhase: Sendable {
    case preparing
    case recording
}

/// The two triggers of a failed exit: explicit user cancel / recovery timeout.
enum FailedExit: Sendable {
    case dismiss
    case recoveryTimeout
}

// MARK: - Harness factories

@MainActor
private func makeIdleHarness() -> MatrixHarness {
    makeHarness()
}

@MainActor
private func makeHarness(
    audio: MockAudioInputSource = MockAudioInputSource(),
    starter: MockSpeechSessionStarter = MockSpeechSessionStarter(),
    clock: ManualSleepClock = ManualSleepClock(),
    publisher: MockTranscriptPublisher = MockTranscriptPublisher(),
    delegate: MockVoiceSessionRunnerDelegate? = nil
) -> MatrixHarness {
    let resolvedDelegate = delegate ?? MockVoiceSessionRunnerDelegate()
    let runner = makeTestVoiceRunner(
        audioInputSource: audio,
        starter: starter,
        publisher: publisher,
        sleepClock: clock,
        minimumRecordingDuration: .zero,
        delegate: resolvedDelegate
    )
    return MatrixHarness(
        runner: runner,
        starter: starter,
        blockingStarter: nil,
        audio: audio,
        clock: clock,
        delegate: resolvedDelegate,
        publisher: publisher,
        capturer: nil
    )
}

@MainActor
private func makePreparingHarness(
    source: PhysicalControlSourceKind,
    starter: MockSpeechSessionStarter = MockSpeechSessionStarter(),
    audio: MockAudioInputSource = MockAudioInputSource(),
    clock: ManualSleepClock = ManualSleepClock(),
    delegate: MockVoiceSessionRunnerDelegate? = nil
) async throws -> MatrixHarness {
    let resolvedDelegate = delegate ?? MockVoiceSessionRunnerDelegate()
    let capturer = BlockingTranscriptTargetCapturer()
    let publisher = MockTranscriptPublisher()
    let runner = VoiceCaptureSessionRunner(
        audioInputSource: audio,
        speechSessionStarter: starter,
        capabilitiesProvider: MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities()),
        transcriptPublisher: publisher,
        transcriptTargetCapturer: capturer,
        settingsProvider: { VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000) },
        sceneClassifier: DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider()),
        sleepClock: clock,
        minimumRecordingDuration: .zero,
        delegate: resolvedDelegate
    )
    await runner.handleKeyDown(source: source)
    try await eventuallyMatrix { capturer.captureCallCount == 1 && resolvedDelegate.lastSnapshot?.state == .preparing }
    return MatrixHarness(
        runner: runner,
        starter: starter,
        blockingStarter: nil,
        audio: audio,
        clock: clock,
        delegate: resolvedDelegate,
        publisher: publisher,
        capturer: capturer
    )
}

@MainActor
private func makeConnectingHarness(
    source: PhysicalControlSourceKind,
    blockingStarter: BlockingSpeechSessionStarter = BlockingSpeechSessionStarter(),
    audio: MockAudioInputSource = MockAudioInputSource(),
    clock: ManualSleepClock = ManualSleepClock(),
    delegate: MockVoiceSessionRunnerDelegate? = nil
) async throws -> MatrixHarness {
    let resolvedDelegate = delegate ?? MockVoiceSessionRunnerDelegate()
    let publisher = MockTranscriptPublisher()
    let runner = VoiceCaptureSessionRunner(
        audioInputSource: audio,
        speechSessionStarter: blockingStarter,
        capabilitiesProvider: MockCapabilitiesProvider(capabilities: TestFixtures.speechCapabilities()),
        transcriptPublisher: publisher,
        transcriptTargetCapturer: MockTranscriptTargetCapturer(),
        settingsProvider: { VoiceInputSettings(polishEnabled: true, language: nil, sampleRate: 16_000) },
        sceneClassifier: DefaultSceneClassifier(rulesProvider: FixedSceneRulesProvider()),
        sleepClock: clock,
        minimumRecordingDuration: .zero,
        delegate: resolvedDelegate
    )
    await runner.handleKeyDown(source: source)
    try await eventuallyMatrix { blockingStarter.callCount == 1 && resolvedDelegate.lastSnapshot?.state == .connecting }
    return MatrixHarness(
        runner: runner,
        starter: nil,
        blockingStarter: blockingStarter,
        audio: audio,
        clock: clock,
        delegate: resolvedDelegate,
        publisher: publisher,
        capturer: nil
    )
}

@MainActor
private func makeRecordingHarness(
    source: PhysicalControlSourceKind = .onScreenButton,
    audio: MockAudioInputSource = MockAudioInputSource(),
    starter: MockSpeechSessionStarter = MockSpeechSessionStarter(),
    clock: ManualSleepClock = ManualSleepClock(),
    publisher: MockTranscriptPublisher = MockTranscriptPublisher(),
    delegate: MockVoiceSessionRunnerDelegate? = nil,
    caps: SpeechCapabilities = TestFixtures.speechCapabilities(),
    minimumRecordingDuration: Duration = .zero,
    audioRecorder: (any DictationAudioRecorder)? = nil
) async throws -> MatrixHarness {
    let resolvedDelegate = delegate ?? MockVoiceSessionRunnerDelegate()
    let runner = makeTestVoiceRunner(
        audioInputSource: audio,
        starter: starter,
        capabilities: caps,
        publisher: publisher,
        sleepClock: clock,
        minimumRecordingDuration: minimumRecordingDuration,
        audioRecorder: audioRecorder,
        delegate: resolvedDelegate
    )
    await runner.handleKeyDown(source: source)
    try await eventuallyMatrix { resolvedDelegate.lastSnapshot?.state == .recording }
    return MatrixHarness(
        runner: runner,
        starter: starter,
        blockingStarter: nil,
        audio: audio,
        clock: clock,
        delegate: resolvedDelegate,
        publisher: publisher,
        capturer: nil
    )
}

@MainActor
private func makeFinalizingHarness(
    source: PhysicalControlSourceKind = .onScreenButton,
    caps: SpeechCapabilities = noMaxSessionCaps(),
    audio: MockAudioInputSource = MockAudioInputSource(),
    starter: MockSpeechSessionStarter = MockSpeechSessionStarter(),
    clock: ManualSleepClock = ManualSleepClock(),
    publisher: MockTranscriptPublisher = MockTranscriptPublisher(),
    delegate: MockVoiceSessionRunnerDelegate? = nil
) async throws -> MatrixHarness {
    let resolvedDelegate = delegate ?? MockVoiceSessionRunnerDelegate()
    let h = try await makeRecordingHarness(
        source: source,
        audio: audio,
        starter: starter,
        clock: clock,
        publisher: publisher,
        delegate: resolvedDelegate,
        caps: caps
    )
    await h.runner.requestEnd()
    try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .finalizing }
    return h
}

@MainActor
private func makeFailedHarness(
    audio: MockAudioInputSource = MockAudioInputSource(),
    clock: ManualSleepClock = ManualSleepClock(),
    delegate: MockVoiceSessionRunnerDelegate? = nil
) async throws -> MatrixHarness {
    let resolvedDelegate = delegate ?? MockVoiceSessionRunnerDelegate()
    audio.permissionStatus = .denied
    let h = makeHarness(audio: audio, clock: clock, delegate: resolvedDelegate)
    await h.runner.handleKeyDown(source: .onScreenButton)
    try await eventuallyMatrix { h.delegate.lastSnapshot?.state == .failed }
    return h
}

private func noMaxSessionCaps() -> SpeechCapabilities {
    TestFixtures.speechCapabilities(
        timeouts: SpeechTimeouts(
            handshake: .seconds(10),
            firstAudio: .seconds(10),
            audioIdle: .seconds(8),
            noSpeech: .seconds(10),
            maxSession: .seconds(15),
            finalizeSettle: .seconds(15),
            polish: .seconds(30)
        )
    )
}

// MARK: - Async utilities

@MainActor
private func eventuallyMatrix(
    timeout: TimeInterval = 2,
    pollInterval: TimeInterval = 0.005,
    condition: @escaping () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() {
            return
        }
        try await Task.sleep(for: .seconds(pollInterval))
    }
    Issue.record("Condition not met before timeout")
}

@MainActor
private func advanceFirstSleep(_ clock: ManualSleepClock) async throws {
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline {
        if await clock.requestedDurations.count >= 1 {
            break
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    let pendingCount = await clock.requestedDurations.count
    if pendingCount < 1 {
        Issue.record("Expected at least one pending sleep, found \(pendingCount)")
        return
    }
    await clock.advanceFirst()
    try await Task.sleep(for: .milliseconds(20))
}
