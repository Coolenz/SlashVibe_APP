import Foundation
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

/// Runner audio bypass + terminal state mapping: the recording session shares its source with the ASR line;
/// delivery carries the audio, audio that is too short is discarded, failure keeps the audio (for manual retry), complete audio with no detected speech lands as "recording empty"
/// (a 0-byte capture leaves only the header shell), and cancel / audio-less failure leaves no trace.
@Suite("DictationRunnerAudioBypass")
@MainActor
struct DictationRunnerAudioBypassTests {
    @Test
    func persistenceResultFromOldFailureCannotReplaceNewCapture() async throws {
        let audio = MockAudioInputSource()
        let starter = MockSpeechSessionStarter()
        let delegate = SuspendedRecoveryDelegate()
        let runner = makeTestVoiceRunner(audioInputSource: audio, starter: starter,
            audioRecorder: MockDictationAudioRecorder(), delegate: delegate)
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.snapshots.last?.state == .recording }
        audio.emit(AudioChunk(data: Data(repeating: 0x33, count: 320), format: .deepgramLinear16, sequenceNumber: 0))
        let stopping = Task { await runner.interrupt() }
        try await eventually { delegate.continuation != nil }
        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.snapshots.last?.state == .recording }
        delegate.continuation?.resume(returning: true)
        delegate.continuation = nil
        await stopping.value
        #expect(delegate.snapshots.last?.state == .recording)
        #expect(delegate.snapshots.last?.userMessage == nil)
        await runner.cancel()
    }

    @Test(arguments: [PhysicalControlSourceKind.onScreenButton, .globalShortcut, .globalSpaceKey, .globalRightCommandKey,
                      .keyboardRotaryTest, .screen], [false, true])
    func unauthenticatedSourcesNeverStartCapture(source: PhysicalControlSourceKind, tutorial: Bool) async throws {
        let audio = MockAudioInputSource()
        let starter = MockSpeechSessionStarter()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(audioInputSource: audio, starter: starter,
            authTokenProvider: MockAuthTokenSource(token: nil, localCredentialsPresent: false), delegate: delegate)
        runner.isTutorial = tutorial
        await runner.handleKeyDown(source: source)
        #expect(audio.startCallCount == 0)
        #expect(starter.startRequests.isEmpty)
        try await eventually { delegate.snapshots.last?.state == .failed }
        #expect(delegate.snapshots.last?.userMessage?.key == "voice.error.signInOrConnectSpeech")
    }

    @Test(arguments: [false, true])
    func interruptedCaptureSavesBufferedAudioWithoutFinalizing(waitForHandshake: Bool) async throws {
        let audio = MockAudioInputSource()
        let starter = MockSpeechSessionStarter()
        let recorder = MockDictationAudioRecorder()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(audioInputSource: audio, starter: starter,
                                         recorderSide: recorder, delegate: delegate)
        await runner.handleKeyDown(source: .screen)
        if waitForHandshake {
            try await eventually { delegate.lastSnapshot?.state == .recording }
        }
        audio.emit(AudioChunk(data: Data(repeating: 0x33, count: 320), format: .deepgramLinear16, sequenceNumber: 0))
        audio.emit(AudioChunk(data: Data(repeating: 0x44, count: 160), format: .deepgramLinear16, sequenceNumber: 1))
        await runner.interrupt()
        await runner.interrupt()
        #expect(recorder.lastSession?.appendedBytes == 480)
        #expect(recorder.lastSession?.finished == true)
        #expect(recorder.lastSession?.discarded == false)
        #expect(delegate.completions.count == 1)
        #expect(delegate.completions.last?.audio?.byteCount == 524)
        #expect(delegate.completions.last?.result == nil)
        #expect(delegate.lastSnapshot?.userMessage?.key == "voice.error.deviceDisconnectedSaved")
        #expect(starter.client.finalizeCallCount == 0)
        starter.client.emit(.final(text: "late result", secondPass: nil))
        starter.client.emit(.closed)
        try await Task.sleep(for: .milliseconds(20))
        #expect(delegate.completions.count == 1)
        await runner.cancel()
    }

    @Test
    func cancelledSessionDiscardsAudioWithoutRecording() async throws {
        let starter = MockSpeechSessionStarter()
        let recorder = MockDictationAudioRecorder()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            starter: starter,
            recorderSide: recorder,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        await runner.cancel()
        try await eventually { delegate.lastSnapshot?.state == .idle }

        #expect(recorder.lastSession?.discarded == true)
        #expect(recorder.lastSession?.finished == false)
        let completion = delegate.completions.last
        #expect(completion?.audio == nil)
        #expect(completion?.result == nil)
        if case .cancelled = completion?.kind {} else {
            Issue.record("expected cancelled kind")
        }
    }

    @Test
    func failedAfterAudioFlowedKeepsAudioForRetry() async throws {
        // After the session has started and audio has flowed, a fatal server error → failure is suspended, and the audio is kept for retry
        let audio = MockAudioInputSource()
        let starter = MockSpeechSessionStarter()
        let recorder = MockDictationAudioRecorder()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            audioInputSource: audio,
            starter: starter,
            recorderSide: recorder,
            minimumRecordingDuration: .zero,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .recording }
        audio.emit(AudioChunk(data: Data(repeating: 0x11, count: 3_200), format: .deepgramLinear16, sequenceNumber: 0))
        starter.client.emit(.error(code: "WS_INTERNAL", message: "boom", fatal: true))
        // B-class marker: recording continues, quietly; after stop the failure is settled, and the audio is kept for retry
        try await Task.sleep(for: .milliseconds(50))
        #expect(delegate.lastSnapshot?.state == .recording)
        await runner.handleKeyUp()
        try await eventually { delegate.lastSnapshot?.state == .failed }

        let completion = delegate.completions.last
        #expect(completion?.failure == .server(code: "WS_INTERNAL", message: "boom"))
        #expect(completion?.audio != nil)
        #expect(recorder.lastSession?.finished == true)
        #expect(recorder.lastSession?.discarded == false)
        if case .failed = completion?.kind {} else {
            Issue.record("expected failed kind")
        }
    }

    @Test
    func permissionDeniedFailureCarriesNoAudio() async throws {
        let audio = MockAudioInputSource()
        audio.permissionStatus = .denied
        let recorder = MockDictationAudioRecorder()
        let delegate = MockVoiceSessionRunnerDelegate()
        let runner = makeTestVoiceRunner(
            audioInputSource: audio,
            starter: MockSpeechSessionStarter(),
            recorderSide: recorder,
            delegate: delegate
        )

        await runner.handleKeyDown(source: .onScreenButton)
        try await eventually { delegate.lastSnapshot?.state == .failed }

        let completion = delegate.completions.last
        #expect(completion?.failure == .permissionDenied)
        #expect(completion?.audio == nil)
        #expect(recorder.lastSession == nil)
    }
}

@MainActor
private func makeTestVoiceRunner(
    audioInputSource: any AudioInputSource = MockAudioInputSource(),
    starter: MockSpeechSessionStarter,
    recorderSide: MockDictationAudioRecorder,
    minimumRecordingDuration: Duration = .milliseconds(500),
    delegate: (any VoiceCaptureSessionRunnerDelegate)?
) -> VoiceCaptureSessionRunner {
    makeTestVoiceRunner(
        audioInputSource: audioInputSource,
        starter: starter,
        minimumRecordingDuration: minimumRecordingDuration,
        audioRecorder: recorderSide,
        delegate: delegate
    )
}

@MainActor
private func eventually(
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
private final class SuspendedRecoveryDelegate: VoiceCaptureSessionRunnerDelegate {
    var snapshots: [VoiceSessionSnapshot] = []
    var continuation: CheckedContinuation<Bool, Never>?
    func captureRunnerDidPublish(_ snapshot: VoiceSessionSnapshot) { snapshots.append(snapshot) }
    func captureRunnerDidComplete(_ completion: VoiceSessionCompletion) {}
    func captureRunnerDidCompleteFailure(_ completion: VoiceSessionCompletion) async -> Bool {
        await withCheckedContinuation { continuation = $0 }
    }
}
