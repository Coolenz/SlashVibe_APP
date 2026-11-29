import Foundation

/// Failure to read the dictation audio waveform.
public enum DictationAudioWaveformError: Error, Equatable {
    /// The audio file cannot be read (does not exist / format unsupported / data corrupted).
    case audioUnreadable
}

/// Waveform peak reading of dictation audio, used to render the waveform progress bar.
public protocol DictationAudioWaveformSource: Sendable {
    /// Splits the audio timeline evenly into `barCount` segments and returns the peak amplitude of each segment
    /// (0...1, normalized by the global maximum amplitude; silent segments are 0).
    func peaks(url: URL, barCount: Int) throws -> [Float]
}
