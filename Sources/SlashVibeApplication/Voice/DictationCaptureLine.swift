import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Capture-line start result; the runner maps it onto existing transitions (permissionDenied / captureStartFailed)
/// without adding new state-machine events.
enum CaptureLineStartOutcome {
    case started
    case permissionDenied
    case captureStartFailed
    /// The session was superseded during startup (cancel / a new keyDown advanced the generation): abandon silently, no transition.
    case superseded
}

/// Capture line: owns the physical capture of a single dictation: route preparation, permission gate, start/stop, device tone notification, recording side-channel persistence and capture metering.
///
/// Constraints (docs/modules/VoiceInput/capture-settlement.md "Capture Line Component"):
/// - Capture start and stop are driven only by user input; this type is unaware of session state-machine progress.
/// - Audio chunks already buffered can still be consumed after stop (preroll semantics); the session-side audio pump drains them once the connection is ready.
@MainActor
final class DictationCaptureLine {
    private let audioInputSource: any AudioInputSource
    private let audioRecorder: (any DictationAudioRecorder)?
    private let sleepClock: any SleepClock
    /// When capture runs on the device microphone, reports capture start and stop to the device; nil when the host has no device to notify.
    private let recordingCue: (any DictationRecordingCuePort)?
    private let logHandler: @Sendable (String, LogLevel) -> Void

    /// Audio stream of this capture; nil = not started. The stream is produced as usual when the recording side-channel is off, it is just not persisted.
    private(set) var stream: AsyncThrowingStream<AudioChunk, Error>?
    private(set) var recordingSession: (any DictationAudioRecordingSession)?
    private(set) var captureMeter: AudioCaptureMeter?
    /// Whether the audio pump has started (it only begins consuming the capture stream after the connection is opened); buffering before the pump does not count toward the empty-capture check.
    private(set) var pumpStarted = false
    /// true = stop intent has been expressed or finalization has taken over; used to tell an unexpected audio-pump termination apart from the finalization path.
    private(set) var captureEndExpected = false
    /// This capture has reported start to the device and has not yet reported stop.
    private var recordingCueOpen = false

    /// Sample rate declared for this capture (the recording side-channel and the ASR upload share the same source); nil = not started.
    private(set) var sampleRate: Int?

    /// Recording start/stop of this capture: capture actually started → stop intent. Very-short discard is judged by this duration
    ///(`VoiceSessionCompletion.sessionDuration` is the settlement wall clock including handshake and finalization wait; the two must not be mixed).
    private(set) var recordingStartedAt: Date?
    private(set) var recordingEndedAt: Date?

    /// Recording duration of this capture (seconds); nil = capture not started. Frozen after stop, no longer grows with the wall clock.
    var recordedDuration: TimeInterval? {
        guard let startedAt = recordingStartedAt else { return nil }
        let end = recordingEndedAt ?? Date()
        return max(0, end.timeIntervalSince(startedAt))
    }

    init(
        audioInputSource: any AudioInputSource,
        audioRecorder: (any DictationAudioRecorder)?,
        sleepClock: any SleepClock,
        recordingCue: (any DictationRecordingCuePort)? = nil,
        logHandler: @escaping @Sendable (String, LogLevel) -> Void
    ) {
        self.audioInputSource = audioInputSource
        self.audioRecorder = audioRecorder
        self.sleepClock = sleepClock
        self.recordingCue = recordingCue
        self.logHandler = logHandler
    }

    // MARK: - Start

    /// Start one capture: route preparation → permission gate → start capture (retry once on failure, redoing route preparation before the retry)
    /// → recording side-channel persistence. `shouldContinue` checks at every await resume point that the session is still alive,
    /// preventing a late task from starting a capture that has been superseded (cancel / new keyDown during the permission prompt).
    func begin(
        source: HardwareSourceKind,
        recordAudio: Bool,
        sampleRate: Int,
        shouldContinue: @MainActor () -> Bool
    ) async -> CaptureLineStartOutcome {
        self.sampleRate = sampleRate
        if let routable = audioInputSource as? any HardwareRoutableAudioInputSource {
            await routable.prepareForHardwareSource(source)
        }

        // The microphone permission gate precedes capture: when unauthorized, engine start throws directly, and the permission prompt is asynchronous —
        // starting capture first would show the user "recording failed" instead of the permission prompt/dialog.
        switch audioInputSource.currentRecordPermissionStatus() {
        case .denied:
            return .permissionDenied
        case .undetermined:
            let granted = await audioInputSource.requestRecordPermission()
            guard shouldContinue() else { return .superseded }
            if granted != .granted { return .permissionDenied }
        case .granted:
            break
        }
        guard shouldContinue() else { return .superseded }

        do {
            stream = try await audioInputSource.startCapture()
        } catch {
            logHandler("capture start failed: \(error)", .error)
            guard shouldContinue() else { return .superseded }
            if let routable = audioInputSource as? any HardwareRoutableAudioInputSource {
                await routable.prepareForHardwareSource(source)
            }
            try? await sleepClock.sleep(for: .milliseconds(200))
            guard shouldContinue() else { return .superseded }
            do {
                stream = try await audioInputSource.startCapture()
            } catch {
                logHandler("capture start retry failed: \(error)", .error)
                guard shouldContinue() else { return .superseded }
                return .captureStartFailed
            }
        }
        guard shouldContinue() else { return .superseded }
        recordingStartedAt = Date()

        // The recording side-channel shares its source with the ASR line: persist only after capture is confirmed available; sample rate matches what is sent
        if recordAudio {
            recordingSession = audioRecorder?.startRecording(sampleRate: sampleRate)
        }
        captureMeter = recordingSession == nil ? nil : AudioCaptureMeter()
        // Stop arrived before startup completed (keyUp received during the permission prompt / start retry; endCapture already
        // set the flag): stop as soon as startup completes, closing off "the microphone cannot be turned off"; buffered chunks can still be drained by the audio pump.
        // Such a round never actually recorded, so it does not report start to the device.
        if captureEndExpected {
            await audioInputSource.stopCapture()
        } else {
            await openRecordingCue()
        }
        return .started
    }

    // MARK: - Stop and finalization

    /// Express stop intent and stop capture (unconditional): shared by overlay stop and failure paths.
    func endCapture() async {
        captureEndExpected = true
        markRecordingEnded()
        await audioInputSource.stopCapture()
        await closeRecordingCue()
    }

    /// Conditional stop at the finalization-drain entry: if stop intent was already expressed, do not stop again
    /// (the number of stop calls on the capture source is test-observable behavior and must not be swallowed by making it idempotent).
    func stopIfNotEnded() async {
        guard !captureEndExpected else { return }
        captureEndExpected = true
        markRecordingEnded()
        await audioInputSource.stopCapture()
        await closeRecordingCue()
    }

    private func markRecordingEnded() {
        if recordingEndedAt == nil {
            recordingEndedAt = Date()
        }
    }

    /// Only a capture actually running on the device microphone notifies the device; a round that fell back to another microphone plays no tone.
    private func openRecordingCue() async {
        guard let recordingCue,
              let routable = audioInputSource as? any HardwareRoutableAudioInputSource,
              await routable.isCapturingFromDeviceMicrophone()
        else { return }
        recordingCueOpen = true
        await recordingCue.recordingStarted()
    }

    /// Stop is reported only after capture stops, so the device produces the recognition result after the stop tone.
    private func closeRecordingCue() async {
        guard recordingCueOpen else { return }
        recordingCueOpen = false
        await recordingCue?.recordingStopped()
    }

    func markPumpStarted() {
        pumpStarted = true
    }

    /// Manual drain when the pump never started: pour buffered chunks into the recording side-channel (used only by failure paths that keep the recording on interruption).
    func drainUnpumpedStream() async {
        guard !pumpStarted, let stream else { return }
        do {
            for try await chunk in stream {
                recordingSession?.append(chunk.data)
                captureMeter?.add(chunk.data.count)
            }
        } catch {
            logHandler("interrupted capture drain failed: \(error.localizedDescription)", .warning)
        }
    }

    /// Empty-capture check: the pump started but received 0 bytes throughout (input source missing, etc.), same criterion as WS_NO_SPEECH.
    var isEmptyCapture: Bool {
        pumpStarted && captureMeter?.totalBytes == 0
    }

    /// Measured duration of persisted audio (s16le mono byte conversion, same basis as record-page playback).
    /// Returns nil for a header-only file (≤44 bytes) or no file; the caller falls back to the session wall clock.
    func audioDuration(of file: DictationAudioFile?) -> TimeInterval? {
        guard let file, let sampleRate,
              file.byteCount > DictationAudioFile.wavHeaderByteCount
        else { return nil }
        return TimeInterval(file.byteCount - DictationAudioFile.wavHeaderByteCount)
            / TimeInterval(sampleRate * 2)
    }

    func finishAudio(retention: DictationAudioRetention) async -> DictationAudioFile? {
        guard let session = recordingSession else { return nil }
        recordingSession = nil
        guard let file = await session.finish(retention: retention) else {
            logHandler("dictation audio recording dropped (empty or write failed)", .warning)
            return nil
        }
        return file
    }

    func discardAudio() async {
        guard let session = recordingSession else { return }
        recordingSession = nil
        await session.discard()
    }

    // MARK: - Session boundaries

    /// New session start: clear the previous capture state.
    func resetForNewSession() {
        stream = nil
        recordingSession = nil
        captureMeter = nil
        pumpStarted = false
        captureEndExpected = false
        sampleRate = nil
        recordingStartedAt = nil
        recordingEndedAt = nil
    }

    /// Session termination (teardown): stop capture; setting captureEndExpected suppresses the late pump-termination check.
    func reset() async {
        stream = nil
        captureMeter = nil
        pumpStarted = false
        captureEndExpected = true
        recordingStartedAt = nil
        recordingEndedAt = nil
        await audioInputSource.stopCapture()
        await closeRecordingCue()
    }
}
