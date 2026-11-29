import AVFoundation
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// AVAudioFile waveform peak reader adapter: decodes the whole file, then aggregates peaks evenly along the time axis.
/// Dictation recordings are short mono WAV, so the memory and time cost of reading the whole file are negligible.
public final class AVDictationAudioWaveformReader: DictationAudioWaveformSource, @unchecked Sendable {
    public init() {}

    public func peaks(url: URL, barCount: Int) throws -> [Float] {
        precondition(barCount > 0, "barCount must be positive")
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw DictationAudioWaveformError.audioUnreadable
        }
        guard
            file.length > 0,
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: AVAudioFrameCount(file.length)
            ),
            let channel = buffer.floatChannelData?[0]
        else {
            throw DictationAudioWaveformError.audioUnreadable
        }
        do {
            try file.read(into: buffer)
        } catch {
            throw DictationAudioWaveformError.audioUnreadable
        }

        let frameTotal = Int(buffer.frameLength)
        guard frameTotal > 0 else { return [] }

        var peaks = [Float](repeating: 0, count: barCount)
        let segment = Double(frameTotal) / Double(barCount)
        for bar in 0..<barCount {
            let start = Int(Double(bar) * segment)
            let end = min(frameTotal, max(start + 1, Int(Double(bar + 1) * segment)))
            var peak: Float = 0
            for frame in start..<end {
                peak = max(peak, abs(channel[frame]))
            }
            peaks[bar] = peak
        }

        let maxPeak = peaks.max() ?? 0
        guard maxPeak > 0 else { return peaks }
        for index in peaks.indices {
            peaks[index] = min(1, peaks[index] / maxPeak)
        }
        return peaks
    }
}
