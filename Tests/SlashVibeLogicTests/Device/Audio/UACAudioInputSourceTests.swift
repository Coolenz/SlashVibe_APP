import CoreAudio
import Foundation
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDomain
@testable import SlashVibeInfrastructure

@Suite
struct UACAudioInputSourceTests {
    /// 32 kHz mono passes through as 16 kHz ASR blocks; the simulated device's mirror level gets every block through the observer.
    @Test
    func accepts32KMonoAndPreservesChunksForConsumers() async throws {
        let upstream = UACTestAudioInputSource(chunks: [Self.nonZeroChunk])
        let source = makeSource(source: upstream)

        let stream = try await source.startCapture()
        var iterator = stream.makeAsyncIterator()
        let chunk = try await iterator.next()

        #expect(chunk == Self.nonZeroChunk)
        #expect(chunk?.format == .deepgramLinear16)
        await source.stopCapture()

        let observedUpstream = UACTestAudioInputSource(chunks: [Self.nonZeroChunk])
        let observedSource = makeSource(source: observedUpstream)
        let observed = ObservedChunks()
        observedSource.setPCMObserver { observed.append($0) }
        let observedStream = try await observedSource.startCapture()
        var observedIterator = observedStream.makeAsyncIterator()
        _ = try await observedIterator.next()
        #expect(observed.values == [Self.nonZeroChunk])
        await observedSource.stopCapture()
    }

    @Test
    func rejectsUnexpectedNativeSampleRateBeforeStartingCapture() async {
        let upstream = UACTestAudioInputSource(chunks: [Self.nonZeroChunk])
        let source = makeSource(
            source: upstream,
            nativeFormat: NativeInputStreamFormat(
                sampleRate: 48_000,
                channelCount: 1,
                isInterleaved: true,
                bitsPerChannel: 16,
                isFloat: false
            )
        )

        await #expect(throws: UACAudioInputError.incompatibleNativeFormat) {
            _ = try await source.startCapture()
        }
        #expect(upstream.startCallCount == 0)
    }

    @Test
    func allZeroStartupTimesOutAndStopsCoreAudioSource() async {
        let upstream = UACTestAudioInputSource(
            chunks: [AudioChunk(
                data: Data(repeating: 0, count: 64),
                format: .deepgramLinear16,
                sequenceNumber: 0
            )]
        )
        let source = makeSource(source: upstream, startupTimeout: .milliseconds(20))

        await #expect(throws: UACAudioInputError.startupTimedOut) {
            _ = try await source.startCapture()
        }
        #expect(upstream.stopCallCount == 2)
    }

    @Test
    func missingDeviceFailsWithoutStartingCoreAudioSource() async {
        let upstream = UACTestAudioInputSource(chunks: [Self.nonZeroChunk])
        let source = UACAudioInputSource(
            deviceProvider: { nil },
            nativeFormatProvider: { _ in Self.nativeFormat },
            source: upstream,
            startupTimeout: .milliseconds(20)
        )

        await #expect(throws: UACAudioInputError.deviceUnavailable) {
            _ = try await source.startCapture()
        }
        #expect(upstream.startCallCount == 0)
    }

    private func makeSource(
        source: UACTestAudioInputSource,
        nativeFormat: NativeInputStreamFormat = Self.nativeFormat,
        startupTimeout: Duration = .milliseconds(100)
    ) -> UACAudioInputSource {
        UACAudioInputSource(
            deviceProvider: { Self.device },
            nativeFormatProvider: { _ in nativeFormat },
            source: source,
            startupTimeout: startupTimeout
        )
    }

    private static let device = SlashVibeUACAudioDeviceDescriptor(
        uid: "slashvibe-uac",
        name: "SlashVibe USB Microphone",
        manufacturer: "SlashVibe",
        transportType: kAudioDeviceTransportTypeUSB,
        modelUID: "SlashVibe-UAC2",
        vendorID: SlashVibeUACDeviceCatalog.slashVibeVendorID,
        productID: SlashVibeUACDeviceCatalog.slashVibeScreenProductID,
        productName: "SlashVibe Screen"
    )

    private static let nativeFormat = NativeInputStreamFormat(
        sampleRate: 32_000,
        channelCount: 1,
        isInterleaved: true,
        bitsPerChannel: 16,
        isFloat: false
    )

    private static let nonZeroChunk = AudioChunk(
        data: Data([1, 0, 2, 0]),
        format: .deepgramLinear16,
        sequenceNumber: 0
    )
}

private final class ObservedChunks: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [AudioChunk] = []

    func append(_ chunk: AudioChunk) {
        lock.withLock { chunks.append(chunk) }
    }

    var values: [AudioChunk] { lock.withLock { chunks } }
}

private final class UACTestAudioInputSource: AudioInputSource, @unchecked Sendable {
    let audioLevels = AsyncStream<AudioLevelSample> { $0.finish() }
    private let chunks: [AudioChunk]
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0

    init(chunks: [AudioChunk]) {
        self.chunks = chunks
    }

    func currentRecordPermissionStatus() -> AudioInputPermissionStatus { .granted }
    func requestRecordPermission() async -> AudioInputPermissionStatus { .granted }

    func startCapture() async throws -> AsyncThrowingStream<AudioChunk, Error> {
        startCallCount += 1
        return AsyncThrowingStream { continuation in
            self.continuation = continuation
            chunks.forEach { continuation.yield($0) }
        }
    }

    func stopCapture() async {
        stopCallCount += 1
        continuation?.finish()
        continuation = nil
    }
}
