import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

public enum UACAudioInputError: LocalizedError, Sendable, Equatable {
    case deviceUnavailable
    case nativeFormatUnavailable
    case incompatibleNativeFormat
    case startupTimedOut
    case streamEndedBeforeAudio

    public var errorDescription: String? {
        switch self {
        case .deviceUnavailable:
            return "SlashVibe USB microphone is unavailable."
        case .nativeFormatUnavailable:
            return "SlashVibe USB microphone format is unavailable."
        case .incompatibleNativeFormat:
            return "SlashVibe USB microphone must provide 32 kHz mono audio."
        case .startupTimedOut:
            return "SlashVibe USB microphone did not provide non-zero audio before timeout."
        case .streamEndedBeforeAudio:
            return "SlashVibe USB microphone stopped before providing audio."
        }
    }
}

/// CoreAudio-backed SlashVibe UAC input. The source never changes the macOS
/// global default input; it binds the AVAudioEngine to the matched UAC UID.
public final class UACAudioInputSource: AudioInputSource, @unchecked Sendable {
    public let audioLevels: AsyncStream<AudioLevelSample>

    private let deviceProvider: @Sendable () -> SlashVibeUACAudioDeviceDescriptor?
    private let nativeFormatProvider: @Sendable (SlashVibeUACAudioDeviceDescriptor) -> NativeInputStreamFormat?
    private let source: any AudioInputSource
    private let startupTimeout: Duration
    private let stateLock = NSLock()
    private var forwardingTask: Task<Void, Never>?
    private var pcmObserver: (@Sendable (AudioChunk) -> Void)?

    public init(
        deviceProvider: @escaping @Sendable () -> SlashVibeUACAudioDeviceDescriptor? = {
            SlashVibeUACDeviceCatalog.slashVibeUACDevice()
        },
        targetSampleRateProvider: @escaping @Sendable () -> Int = { 16_000 },
        startupTimeout: Duration = .seconds(2)
    ) {
        self.deviceProvider = deviceProvider
        self.nativeFormatProvider = { device in
            guard let deviceID = AudioInputDeviceCatalog.deviceID(forUID: device.uid) else {
                return nil
            }
            return AudioInputDeviceCatalog.nativeInputStreamFormat(deviceID: deviceID)
        }
        self.source = SystemMicCaptureSource(
            preferredDeviceUIDProvider: {
                deviceProvider()?.uid
            },
            targetSampleRateProvider: targetSampleRateProvider
        )
        self.startupTimeout = startupTimeout
        audioLevels = source.audioLevels
    }

    init(
        deviceProvider: @escaping @Sendable () -> SlashVibeUACAudioDeviceDescriptor?,
        nativeFormatProvider: @escaping @Sendable (SlashVibeUACAudioDeviceDescriptor) -> NativeInputStreamFormat?,
        source: any AudioInputSource,
        startupTimeout: Duration
    ) {
        self.deviceProvider = deviceProvider
        self.nativeFormatProvider = nativeFormatProvider
        self.source = source
        self.startupTimeout = startupTimeout
        audioLevels = source.audioLevels
    }

    public func currentRecordPermissionStatus() -> AudioInputPermissionStatus {
        source.currentRecordPermissionStatus()
    }

    public func requestRecordPermission() async -> AudioInputPermissionStatus {
        await source.requestRecordPermission()
    }

    /// Side-path observation of every captured audio chunk, called after the dictation chunk is enqueued: the observer may only enqueue and must not block capture.
    public func setPCMObserver(_ observer: (@Sendable (AudioChunk) -> Void)?) {
        stateLock.withLock { pcmObserver = observer }
    }

    public func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        await stopCapture()
        guard let device = deviceProvider(), device.isSlashVibeUAC else {
            throw UACAudioInputError.deviceUnavailable
        }
        guard let nativeFormat = nativeFormatProvider(device) else {
            throw UACAudioInputError.nativeFormatUnavailable
        }
        guard abs(nativeFormat.sampleRate - 32_000) < 1,
              nativeFormat.channelCount == 1 else {
            throw UACAudioInputError.incompatibleNativeFormat
        }
        SlashVibeLog.log(
            "UAC capture selecting device name=\(device.name) uid=\(device.uid) " +
            "nativeRate=\(nativeFormat.sampleRate) channels=\(nativeFormat.channelCount)",
            category: .voice
        )
        let upstream = try await source.startCapture()

        var signalContinuation: AsyncThrowingStream<Void, Error>.Continuation?
        let startupSignal = AsyncThrowingStream<Void, Error>(bufferingPolicy: .bufferingNewest(1)) {
            signalContinuation = $0
        }
        var outputContinuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
        let output = AsyncThrowingStream<AudioChunk, Error>(bufferingPolicy: .bufferingNewest(64)) {
            outputContinuation = $0
        }
        guard let signalContinuation, let outputContinuation else {
            await source.stopCapture()
            throw UACAudioInputError.streamEndedBeforeAudio
        }

        let forwardingTask = Task {
            var hasUsableAudio = false
            do {
                for try await chunk in upstream {
                    outputContinuation.yield(chunk)
                    self.observe(chunk)
                    if !hasUsableAudio && chunk.data.contains(where: { $0 != 0 }) {
                        hasUsableAudio = true
                        signalContinuation.yield(())
                        signalContinuation.finish()
                    }
                }
                if !hasUsableAudio {
                    signalContinuation.finish(throwing: UACAudioInputError.streamEndedBeforeAudio)
                }
                outputContinuation.finish()
            } catch {
                signalContinuation.finish(throwing: error)
                outputContinuation.finish(throwing: error)
            }
        }
        stateLock.withLock { self.forwardingTask = forwardingTask }

        do {
            try await waitForUsableAudio(startupSignal)
            return output
        } catch {
            forwardingTask.cancel()
            await source.stopCapture()
            stateLock.withLock { self.forwardingTask = nil }
            throw error
        }
    }

    public func stopCapture() async {
        let task = stateLock.withLock {
            let task = forwardingTask
            forwardingTask = nil
            return task
        }
        task?.cancel()
        await source.stopCapture()
    }

    private func observe(_ chunk: AudioChunk) {
        stateLock.withLock { pcmObserver }?(chunk)
    }

    private func waitForUsableAudio(
        _ startupSignal: AsyncThrowingStream<Void, Error>
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for try await _ in startupSignal {
                    return
                }
                throw UACAudioInputError.streamEndedBeforeAudio
            }
            group.addTask { [startupTimeout] in
                try await Task.sleep(for: startupTimeout)
                throw UACAudioInputError.startupTimedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw UACAudioInputError.streamEndedBeforeAudio
            }
            return result
        }
    }
}
