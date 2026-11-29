import AVFoundation
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public enum ScreenSoundAssetPreparationError: Error, Sendable {
    case unsupportedFormat
    case emptyAsset
    case durationExceeded
    case conversionFailed
}

public struct AVFoundationScreenSoundAssetPreparer: ScreenSoundAssetPreparer {
    public init() {}

    static func maximumPCMFrameCount(for durationSeconds: Double) -> Int {
        ScreenSoundAssetFormat.maximumPCMFrameCount(
            for: durationSeconds
        )
    }

    static func requiredPCMFrameCount(for durationSeconds: Double) -> Int {
        ScreenSoundAssetFormat.requiredPCMFrameCount(
            for: durationSeconds
        )
    }

    static func maximumPCMByteCount(for durationSeconds: Double) -> Int {
        ScreenSoundAssetFormat.maximumPCMByteCount(
            for: durationSeconds
        )
    }

    public func preparePCM(
        from url: URL,
        maximumDurationSeconds: Double
    ) async throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        guard sourceFormat.sampleRate > 0, file.length > 0 else {
            throw ScreenSoundAssetPreparationError.emptyAsset
        }
        let duration = Double(file.length) / sourceFormat.sampleRate
        guard duration <= maximumDurationSeconds else {
            throw ScreenSoundAssetPreparationError.durationExceeded
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: ScreenSoundAssetFormat.sampleRateHz,
            channels: AVAudioChannelCount(
                ScreenSoundAssetFormat.channelCount
            ),
            interleaved: true
        ), let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw ScreenSoundAssetPreparationError.unsupportedFormat
        }

        // The wire contract is a byte limit, not merely a metadata duration.
        // A fractional source frame can round up during resampling, so reject
        // it before conversion rather than producing a payload the transport
        // must reject after the user has already waited for conversion.
        let maximumTargetFrames = Self.maximumPCMFrameCount(
            for: maximumDurationSeconds
        )
        guard maximumTargetFrames > 0 else {
            throw ScreenSoundAssetPreparationError.durationExceeded
        }
        let requestedTargetFrames = Self.requiredPCMFrameCount(for: duration)
        guard requestedTargetFrames <= maximumTargetFrames else {
            throw ScreenSoundAssetPreparationError.durationExceeded
        }

        let sourceCapacity = AVAudioFrameCount(file.length)
        guard let sourceBuffer = AVAudioPCMBuffer(
            pcmFormat: sourceFormat,
            frameCapacity: sourceCapacity
        ) else {
            throw ScreenSoundAssetPreparationError.conversionFailed
        }
        try file.read(into: sourceBuffer)
        let input = ConverterInput(sourceBuffer: sourceBuffer)
        let targetCapacity = AVAudioFrameCount(
            requestedTargetFrames
        )
        guard let targetBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: max(1, targetCapacity)
        ) else {
            throw ScreenSoundAssetPreparationError.conversionFailed
        }

        var conversionError: NSError?
        let status = converter.convert(
            to: targetBuffer,
            error: &conversionError
        ) { _, inputStatus in
            if input.supplied {
                inputStatus.pointee = .endOfStream
                return nil
            }
            input.supplied = true
            inputStatus.pointee = .haveData
            return input.sourceBuffer
        }
        guard conversionError == nil,
              status == .haveData || status == .endOfStream,
              targetBuffer.frameLength > 0,
              let samples = targetBuffer.int16ChannelData?[0] else {
            throw ScreenSoundAssetPreparationError.conversionFailed
        }
        let byteCount = Int(targetBuffer.frameLength)
            * ScreenSoundAssetFormat.bytesPerSample
            * ScreenSoundAssetFormat.channelCount
        let maximumByteCount = Self.maximumPCMByteCount(
            for: maximumDurationSeconds
        )
        guard byteCount > 0, byteCount <= maximumByteCount else {
            throw ScreenSoundAssetPreparationError.durationExceeded
        }
        return Data(
            bytes: samples,
            count: byteCount
        )
    }
}

/// The input block of `AVAudioConverter.convert` is annotated `@Sendable` by the SDK,
/// but actually executes synchronously on the convert call thread. This holder class exists only for that annotation, to gather
/// mutable state and the non-Sendable `AVAudioPCMBuffer`, and does not represent real sharing across concurrency domains.
private final class ConverterInput: @unchecked Sendable {
    let sourceBuffer: AVAudioPCMBuffer
    var supplied = false

    init(sourceBuffer: AVAudioPCMBuffer) {
        self.sourceBuffer = sourceBuffer
    }
}
