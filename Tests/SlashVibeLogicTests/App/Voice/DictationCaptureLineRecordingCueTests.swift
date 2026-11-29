import Foundation
import Testing
@testable import SlashVibeApplication
import SlashVibeDomain

/// Contract tests for the capture line reporting dictation capture start/stop to the device.
@Suite
@MainActor
struct DictationCaptureLineRecordingCueTests {
    @Test(arguments: [true, false])
    func onlyCapturesOnTheDeviceMicrophoneAreReported(usesDeviceMicrophone: Bool) async {
        let audio = MockRoutableAudioInputSource()
        audio.capturesFromDeviceMicrophone = usesDeviceMicrophone
        let cue = RecordingCueRecorder()
        let line = makeLine(audio: audio, cue: cue)

        let outcome = await line.begin(
            source: .screen, recordAudio: false, sampleRate: 16_000, shouldContinue: { true })

        // The cue sounds only for a capture actually opened on the Screen microphone; turns that fall back to another microphone are always silent.
        #expect(outcome == .started)
        #expect(cue.events == (usesDeviceMicrophone ? [.started] : []))
        await line.stopIfNotEnded()
        #expect(cue.events == (usesDeviceMicrophone ? [.started, .stopped] : []))
    }

    @Test
    func aRoundCancelledBeforeCaptureOpensIsNeverReported() async {
        let audio = GatedRoutableAudioInputSource()
        let cue = RecordingCueRecorder()
        let line = makeLine(audio: audio, cue: cue)
        let opening = Task {
            await line.begin(source: .screen, recordAudio: false, sampleRate: 16_000, shouldContinue: { true })
        }
        await audio.waitUntilStarting()

        await line.endCapture()
        audio.releaseStart()

        // A turn cancelled before startup completes does not replay: no start was ever reported, so there is no stop.
        #expect(await opening.value == .started)
        #expect(cue.events.isEmpty)
    }

    enum StopPath: CaseIterable, Sendable {
        case endCapture
        case stopIfNotEnded
        case reset

        func run(on line: DictationCaptureLine) async {
            switch self {
            case .endCapture: await line.endCapture()
            case .stopIfNotEnded: await line.stopIfNotEnded()
            case .reset: await line.reset()
            }
        }
    }

    @Test(arguments: StopPath.allCases)
    func everyStopPathReportsTheStopExactlyOnce(_ path: StopPath) async {
        let audio = MockRoutableAudioInputSource()
        audio.capturesFromDeviceMicrophone = true
        let cue = RecordingCueRecorder()
        let line = makeLine(audio: audio, cue: cue)
        _ = await line.begin(
            source: .screen, recordAudio: false, sampleRate: 16_000, shouldContinue: { true })

        await path.run(on: line)
        await line.endCapture()

        // Cancelling an already-started recording also sends stop; the device drops repeated stops for the same turn as out of order, and the host sends only once.
        #expect(cue.events == [.started, .stopped])
    }

    private func makeLine(
        audio: any AudioInputSource, cue: RecordingCueRecorder
    ) -> DictationCaptureLine {
        DictationCaptureLine(
            audioInputSource: audio, audioRecorder: nil, sleepClock: ImmediateSleepClock(),
            recordingCue: cue, logHandler: { _, _ in })
    }
}

private final class RecordingCueRecorder: DictationRecordingCuePort, @unchecked Sendable {
    enum Event: Equatable {
        case started
        case stopped
    }

    private let lock = NSLock()
    private var stored: [Event] = []
    var events: [Event] { lock.withLock { stored } }

    func recordingStarted() { lock.withLock { stored.append(.started) } }
    func recordingStopped() { lock.withLock { stored.append(.stopped) } }
}

/// An audio source that suspends at capture start, used to express the stop intent before the capture opens.
private final class GatedRoutableAudioInputSource: MockAudioInputSource, HardwareRoutableAudioInputSource,
    @unchecked Sendable
{
    private let entered = AsyncStream<Void>.makeStream()
    private var release: CheckedContinuation<Void, Never>?

    func prepareForHardwareSource(_ source: HardwareSourceKind) async {}
    func isCapturingFromDeviceMicrophone() async -> Bool { true }

    override func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        entered.continuation.yield(())
        await withCheckedContinuation { release = $0 }
        return try await super.startCapture()
    }

    func waitUntilStarting() async {
        for await _ in entered.stream { return }
    }

    func releaseStart() {
        release?.resume()
        release = nil
    }
}
