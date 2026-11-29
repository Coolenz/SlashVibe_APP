import Foundation

/// Finds cut points at speech pauses in PCM (s16le mono); each cut point is sent to the adapter as a `pause` hint,
/// for whole-utterance recognition models to segment on. It only counts cut points and does not hold audio (audio is sent separately by the caller).
/// It cuts only when "voice already present + pause long enough + segment long enough"; it never hard-cuts in the middle of speech.
/// For the basis and threshold trade-offs see docs/modules/VoiceInput/custom-speech.md"Pause hints".
struct SpeechPauseSegmenter {
    /// Decision frame length. 20 ms is a common frame length in speech processing: short enough that the resolution of pause duration is adequate.
    static let frameDuration = 0.02
    /// Continuous silence required for a cut. Pauses between words in fluent speech are mostly within 250 ms, hesitation within a sentence is about 300-600 ms,
    /// and sentence / clause boundaries are usually above 600 ms; 700 ms is chosen so the cut lands on a sentence boundary rather than in the middle of a sentence,
    /// at the cost of waiting an extra 0.7 s after each segment ends before the hint is sent (this does not affect the wait after key release).
    static let pauseDuration = 0.7
    /// Minimum duration of a segment. Short fragments within a few seconds lack context, and Whisper-type models are more likely to misrecognize or invent words,
    /// and too many segments also amplify the round-trip overhead of each request; 4 s is roughly one complete short sentence.
    static let minimumSegmentDuration = 4.0
    /// Decibels by which voice must exceed the noise floor. 12 dB is about 4x amplitude: enough to ride over the fluctuation of steady noise such as fans and air conditioners,
    /// and speech at normal volume is generally above the noise floor by 20 dB or more.
    static let speechMarginDB = 12.0
    /// Absolute lower bound of voice (dBFS). In digital silence the noise floor tends to negative infinity, and without this lower bound
    /// even extremely faint background noise would be treated as voice.
    static let minimumSpeechLevelDB = -50.0
    /// Decibels by which the noise floor recovers upward per frame (about 2.5 dB/s): it catches up within a few seconds when the environment gets louder, yet is not lifted too much by voice during speech.
    static let noiseFloorRisePerFrameDB = 0.05
    /// Starting point and lower bound of the noise floor (the magnitude of a quiet room). Starting low means voice can be detected even when speaking right away;
    /// when the environment itself is loud, the noise floor takes a few seconds to rise, during which it only cuts fewer segments and does not wrongly swallow voice.
    static let initialNoiseFloorDB = -70.0
    static let minimumNoiseFloorDB = -90.0

    private let bytesPerFrame: Int
    private let pauseFrames: Int
    private let minimumSegmentFrames: Int

    private var pending = Data()
    private var segmentFrames = 0
    private var segmentHasSpeech = false
    private var trailingSilentFrames = 0
    private var noiseFloorDB = SpeechPauseSegmenter.initialNoiseFloorDB

    init(sampleRate: Int) {
        precondition(sampleRate > 0, "sample rate must be positive")
        let samplesPerFrame = max(1, Int((Double(sampleRate) * Self.frameDuration).rounded()))
        bytesPerFrame = samplesPerFrame * 2
        pauseFrames = Int((Self.pauseDuration / Self.frameDuration).rounded())
        let minimumSegmentBytes = Int(Double(sampleRate) * Self.minimumSegmentDuration) * 2
        minimumSegmentFrames = (minimumSegmentBytes + bytesPerFrame - 1) / bytesPerFrame
    }

    /// Appends audio and returns the number of cut points that appeared after this append (usually 0 or 1). A tail shorter than one frame is left for next time.
    mutating func append(_ pcm: Data) -> Int {
        pending.append(pcm)
        var cuts = 0
        var offset = pending.startIndex
        while pending.endIndex - offset >= bytesPerFrame {
            let frame = pending[offset..<(offset + bytesPerFrame)]
            offset += bytesPerFrame
            segmentFrames += 1
            if isSpeech(frame) {
                segmentHasSpeech = true
                trailingSilentFrames = 0
            } else {
                trailingSilentFrames += 1
            }
            if segmentHasSpeech, trailingSilentFrames >= pauseFrames, segmentFrames >= minimumSegmentFrames {
                cuts += 1
                segmentFrames = 0
                segmentHasSpeech = false
                trailingSilentFrames = 0
            }
        }
        pending = Data(pending[offset...])
        return cuts
    }

    private mutating func isSpeech(_ frame: Data) -> Bool {
        let level = Self.levelDB(frame)
        let speech = level >= Self.minimumSpeechLevelDB && level >= noiseFloorDB + Self.speechMarginDB
        noiseFloorDB = max(Self.minimumNoiseFloorDB, min(level, noiseFloorDB + Self.noiseFloorRisePerFrameDB))
        return speech
    }

    /// Frame RMS level (dBFS); an all-zero frame is negative infinity.
    static func levelDB(_ frame: Data) -> Double {
        var sumOfSquares = 0.0
        var count = 0
        frame.withUnsafeBytes { raw in
            count = raw.count / 2
            for index in 0..<count {
                let sample = raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                let value = Double(Int16(littleEndian: sample)) / 32_768
                sumOfSquares += value * value
            }
        }
        guard count > 0, sumOfSquares > 0 else { return -.infinity }
        return 10 * log10(sumOfSquares / Double(count))
    }
}
