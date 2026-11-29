import Foundation

/// Reference to a dictation audio file already written to disk. fileName is relative to the dictation audio directory, which Infrastructure manages.
public struct DictationAudioFile: Sendable, Equatable {
    /// Byte count of the PCM WAV header (the recorder always writes a 44-byte header): a file containing only the header = an empty-recording placeholder shell;
    /// `DictationRecord.status` derives the empty-recording state from byteCount ≤ this value.
    public static let wavHeaderByteCount = 44

    public let fileName: String
    /// File byte count (including the WAV header; equal to `wavHeaderByteCount` = empty-recording placeholder shell).
    public let byteCount: Int

    public init(fileName: String, byteCount: Int) {
        self.fileName = fileName
        self.byteCount = byteCount
    }
}

/// How the audio is archived at finalization.
public enum DictationAudioRetention: Sendable {
    /// Keep the full PCM: successful delivery, or failure parked (the audio can be retried manually).
    case full
    /// Keep only the 44-byte header placeholder shell and trim the PCM already captured: no speech detected / empty capture,
    /// replaying silence is bound to be useless, and the header shell serves as evidence that "the recording is empty" (`DictationRecord.status` derives from it).
    case headerShellOnly
}

/// Audio recording session for a single dictation.
/// The PCM appended must match the bytes sent to the ASR (s16le / mono / the sample rate declared by `sampleRate`),
/// ensuring that the replayed audio is exactly what the server "heard". A write failure does not throw: it marks itself invalid internally and stops writing,
/// and the recording side path must not interrupt the main dictation pipeline.
public protocol DictationAudioRecordingSession: Sendable {
    /// Append a chunk of PCM (non-blocking enqueue).
    func append(_ pcmData: Data)
    /// Finalize to disk and return a file reference. When `.full` has no valid data (0 bytes), it is cleaned up as waste and returns nil;
    /// `.headerShellOnly` keeps an empty WAV containing only the header as record evidence.
    func finish(retention: DictationAudioRetention) async -> DictationAudioFile?
    /// Discard this recording and delete the file (idempotent).
    func discard() async
}

/// Dictation audio recorder. One session is created at the start of each dictation session.
public protocol DictationAudioRecorder: Sendable {
    func startRecording(sampleRate: Int) -> any DictationAudioRecordingSession
}
