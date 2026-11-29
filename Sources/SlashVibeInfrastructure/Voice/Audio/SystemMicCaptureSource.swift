@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

enum AudioInputResolutionError: LocalizedError {
    case systemDefaultUnavailable
    case selectedDeviceUnavailable
    case nativeFormatUnavailable
    case deviceBindingFailed

    var errorDescription: String? {
        switch self {
        case .systemDefaultUnavailable:
            return "No system default input device is available."
        case .selectedDeviceUnavailable:
            return "The selected input device is unavailable."
        case .nativeFormatUnavailable:
            return "The input device's native stream format is unavailable."
        case .deviceBindingFailed:
            return "Failed to bind the input device to the audio engine."
        }
    }
}

/// System microphone capture source: a single `AVAudioEngine` + inputNode tap, started and stopped per session.
///
/// - **Binding is decided by the IO unit's current device**: the inputNode naturally follows the system default input, and `AudioUnitSetProperty` binding happens only when the expected device differs from the IO
///   unit's current device (device selection capability is kept; see `CaptureDeviceBinding` for the decision). Under Bluetooth HFP the HAL input occasionally goes all-zero silent, and a cold rebind hits exactly that — avoiding
///   unnecessary rebinds avoids it.
/// - **Lifecycle**: start/stop are idempotent with synchronous teardown; audio buffering during the handshake is carried by the runner's pendingAudio,
///   and the capture layer holds no pre-roll.
/// - **Observable**: start logs the device and format; stop logs block count / byte count / peak level — all-zero capture can be
///   seen directly in the logs.
public final class SystemMicCaptureSource: NSObject, AudioInputSource, @unchecked Sendable {
    public let audioLevels: AsyncStream<AudioLevelSample>

    private let preferredDeviceUIDProvider: @Sendable () -> String?
    private let requiresSelectedDevice: Bool
    private let targetSampleRateProvider: @Sendable () -> Int
    private let processingQueue = DispatchQueue(
        label: "com.slashvibe.mic-capture",
        qos: .userInitiated
    )
    private let stateLock = NSLock()
    private let engine = AVAudioEngine()
    private let levelsContinuation: AsyncStream<AudioLevelSample>.Continuation
    private nonisolated(unsafe) var configurationObserver: NSObjectProtocol?

    private var activeContinuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var converter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private let deviceBinding = CaptureDeviceBinding.live
    private var isTapInstalled = false
    /// The engine has started for the current capture (protected by stateLock). False between capture setup and engine start completion;
    /// configuration-change notifications delivered in this window do not belong to this capture.
    private var isEngineStarted = false
    private var sequenceNumber: Int64 = 0
    private var chunkCount = 0
    private var byteCount = 0
    private var maxPeak: Double = 0
    private var conversionFailureCount = 0
    /// Side-channel observer, protected by stateLock.
    private var pcmObserver: (@Sendable (AudioChunk) -> Void)?

    /// - Parameter requiresSelectedDevice: capture only the selected device. If none is selected, or the selected device is no longer present, `selectedDeviceUnavailable` is reported
    ///   and the system default input is not followed.
    public init(
        preferredDeviceUIDProvider: @escaping @Sendable () -> String? = { nil },
        requiresSelectedDevice: Bool = false,
        targetSampleRateProvider: @escaping @Sendable () -> Int = { 16_000 }
    ) {
        self.preferredDeviceUIDProvider = preferredDeviceUIDProvider
        self.requiresSelectedDevice = requiresSelectedDevice
        self.targetSampleRateProvider = targetSampleRateProvider
        var capturedLevelsContinuation: AsyncStream<AudioLevelSample>.Continuation?
        self.audioLevels = AsyncStream { continuation in
            capturedLevelsContinuation = continuation
        }
        self.levelsContinuation = capturedLevelsContinuation!
        super.init()
        // The notification is delivered on the engine's internal queue, and here it is only forwarded to the processing queue; the engine must not be stopped or released inside the notification callback
        //(AVAudioEngine.h "AVAudioEngineConfigurationChangeNotification"). The engine also receives this notification after rebinding the input device,
        // so registration must complete before the engine first starts.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.processingQueue.async { self?.handleEngineConfigurationChange() }
        }
    }

    deinit {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
    }

    // MARK: - Permissions

    /// Side-channel observation of every captured audio block, called after the dictation block is enqueued: the observer may only enqueue and must not block capture.
    /// The same contract as `UACAudioInputSource.setPCMObserver`.
    public func setPCMObserver(_ observer: (@Sendable (AudioChunk) -> Void)?) {
        stateLock.withLock { pcmObserver = observer }
    }

    public func currentRecordPermissionStatus() -> AudioInputPermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .denied, .restricted:
            return .denied
        case .notDetermined:
            return .undetermined
        @unknown default:
            return .denied
        }
    }

    public func requestRecordPermission() async -> AudioInputPermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .denied, .restricted:
            return .denied
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted ? .granted : .denied)
                }
            }
        @unknown default:
            return .denied
        }
    }

    // MARK: - Capture lifecycle

    public func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        stopActiveCapture()

        let device = try resolveDesiredDevice()

        var capturedContinuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
        let stream = AsyncThrowingStream<AudioChunk, Error> { continuation in
            capturedContinuation = continuation
        }
        guard let continuation = capturedContinuation else {
            throw AudioInputResolutionError.nativeFormatUnavailable
        }

        let inputNode = engine.inputNode

        try deviceBinding.align(
            audioUnit: inputNode.audioUnit, to: device.deviceID, uid: device.uid)

        let tapFormat = inputNode.inputFormat(forBus: 0)
        guard tapFormat.channelCount > 0, tapFormat.sampleRate > 0 else {
            throw AudioInputResolutionError.nativeFormatUnavailable
        }
        // Conversion target = the user-configured sample rate (the same source as the session.start declaration, ensuring the server interprets bytes at the correct rate)
        let targetSampleRate = targetSampleRateProvider()
        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: tapFormat.sampleRate,
            channels: 1,
            interleaved: false
        ), let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(targetSampleRate),
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: monoFormat, to: targetFormat) else {
            throw AudioInputResolutionError.nativeFormatUnavailable
        }

        stateLock.withLock {
            activeContinuation = continuation
            self.converter = converter
            self.targetFormat = targetFormat
            sequenceNumber = 0
            chunkCount = 0
            byteCount = 0
            maxPeak = 0
            isEngineStarted = false
        }

        inputNode.installTap(
            onBus: 0,
            bufferSize: 1_024,
            format: tapFormat,
            block: { [weak self] buffer, _ in
                guard let self,
                      let copiedBuffer = AudioPCMProcessor.copyPCMBuffer(buffer) else {
                    return
                }
                self.processingQueue.async { [weak self] in
                    self?.handleIncomingBuffer(copiedBuffer)
                }
            }
        )
        isTapInstalled = true

        engine.prepare()
        try startEngineWithRetry()
        stateLock.withLock { isEngineStarted = true }

        SlashVibeLog.log(
            "capture started device=\(device.name) uid=\(device.uid) tap=\(tapFormat) targetRate=\(targetSampleRate)",
            category: .voice
        )
        return stream
    }

    public func stopCapture() async {
        stopActiveCapture()
    }

    private func stopActiveCapture(failure: Error? = nil) {
        let hasActiveCapture = stateLock.withLock { activeContinuation != nil }
        guard hasActiveCapture else { return }

        // The whole wrap-up runs on the processing queue: first wait for in-flight conversions to finish, and be mutually exclusive with the wrap-up after the engine stops (handling of the configuration-change notification).
        processingQueue.sync { finishCapture(failure: failure) }
    }

    /// Wrap up one capture, only on the processing queue: first remove the tap and stop the engine, then end the stream; the wrap-up statistics and the stream end are settled in the same step.
    private func finishCapture(failure: Error?) {
        if isTapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
        engine.stop()

        let stats = stateLock.withLock {
            let stats = (chunkCount: chunkCount, byteCount: byteCount, maxPeak: maxPeak)
            converter = nil
            targetFormat = nil
            isEngineStarted = false
            if let failure {
                activeContinuation?.finish(throwing: failure)
            } else {
                activeContinuation?.finish()
            }
            activeContinuation = nil
            return stats
        }

        SlashVibeLog.log(
            "capture stopped chunks=\(stats.chunkCount) bytes=\(stats.byteCount) maxPeak=\(String(format: "%.4f", stats.maxPeak))",
            category: .voice
        )
    }

    // MARK: - Audio processing

    private func handleIncomingBuffer(_ buffer: AVAudioPCMBuffer) {
        let (converter, targetFormat, continuation, sequence, isFirstChunk) = stateLock.withLock {
            (self.converter, self.targetFormat, activeContinuation, sequenceNumber, chunkCount == 0)
        }
        guard let converter, let targetFormat, let continuation else { return }

        guard let monoBuffer = AudioPCMProcessor.downmixToMonoFloat32(buffer),
              let convertedBuffer = AudioPCMConverter.convertToTargetFormat(
                  buffer: monoBuffer,
                  converter: converter,
                  targetFormat: targetFormat
              ),
              let channelData = convertedBuffer.int16ChannelData
        else {
            // The first failure leaves a warning (a recoverable degradation); later failures of the same kind go only to debug, to avoid flooding the screen on every block
            conversionFailureCount += 1
            if conversionFailureCount == 1 {
                SlashVibeLog.log(
                    "capture conversion failed, dropping buffer",
                    category: .voice,
                    level: .warning
                )
            } else {
                SlashVibeLog.log(
                    "capture conversion failed count=\(conversionFailureCount), dropping buffer",
                    category: .voice,
                    level: .debug
                )
            }
            return
        }

        let byteCount = Int(convertedBuffer.frameLength) * MemoryLayout<Int16>.size
        let data = Data(bytes: channelData[0], count: byteCount)
        let level = AudioPCMProcessor.makeAudioLevelSample(
            samples: channelData[0],
            count: Int(convertedBuffer.frameLength)
        )
        levelsContinuation.yield(level)

        if isFirstChunk {
            SlashVibeLog.log(
                "capture first chunk frames=\(convertedBuffer.frameLength) bytes=\(byteCount) level=\(String(format: "%.4f", level.level)) peak=\(String(format: "%.4f", level.peak))",
                category: .voice
            )
        }

        stateLock.withLock {
            chunkCount += 1
            self.byteCount += byteCount
            maxPeak = max(maxPeak, Double(level.peak))
            let chunk = AudioChunk(
                data: data,
                format: .deepgramLinear16,
                sequenceNumber: sequence
            )
            sequenceNumber += 1
            continuation.yield(chunk)
            pcmObserver?(chunk)
        }
    }

    // MARK: - Device resolution and binding

    private struct DesiredDevice {
        let uid: String
        let name: String
        /// nil: follow the system default input, and the IO unit keeps the device chosen by AVAudioEngine.
        let deviceID: AudioDeviceID?
    }

    private func resolveDesiredDevice() throws -> DesiredDevice {
        let preferredUID = preferredDeviceUIDProvider()?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let preferredUID, !preferredUID.isEmpty {
            guard let deviceID = AudioInputDeviceCatalog.deviceID(forUID: preferredUID) else {
                throw AudioInputResolutionError.selectedDeviceUnavailable
            }
            let name = AudioInputDeviceCatalog.deviceName(for: deviceID) ?? "unknown"
            return DesiredDevice(uid: preferredUID, name: name, deviceID: deviceID)
        }

        guard !requiresSelectedDevice else {
            throw AudioInputResolutionError.selectedDeviceUnavailable
        }

        guard let defaultDevice = AudioInputDeviceCatalog.defaultInputDevice() else {
            SlashVibeLog.log(
                "capture input selection: system default input device is unavailable",
                category: .voice
            )
            throw AudioInputResolutionError.systemDefaultUnavailable
        }
        return DesiredDevice(uid: defaultDevice.uid, name: defaultDevice.name, deviceID: nil)
    }

    private func startEngineWithRetry() throws {
        do {
            try engine.start()
        } catch {
            let nsError = error as NSError
            guard nsError.domain == NSOSStatusErrorDomain, nsError.code == -10_868 else {
                throw error
            }
            SlashVibeLog.log(
                "engine.start failed with -10868, retrying after 150ms",
                category: .voice,
                level: .warning
            )
            engine.stop()
            Thread.sleep(forTimeInterval: 0.15)
            engine.prepare()
            try engine.start()
        }
    }

    /// The engine stopped by itself due to an audio hardware configuration change (AVAudioEngine.h "AVAudioEngineConfigurationChangeNotification").
    /// Rebinding the input device also triggers this notification. When encountered during capture, this capture ends with an error: the subscriber gets an explicit failure
    /// instead of a silent stream. Executed only on the processing queue.
    private func handleEngineConfigurationChange() {
        guard stateLock.withLock({ activeContinuation != nil && isEngineStarted }), !engine.isRunning else {
            return
        }
        SlashVibeLog.log(
            "capture engine stopped by an audio configuration change",
            category: .voice,
            level: .error
        )
        finishCapture(failure: AudioInputCaptureError.interruptedByConfigurationChange)
    }
}
