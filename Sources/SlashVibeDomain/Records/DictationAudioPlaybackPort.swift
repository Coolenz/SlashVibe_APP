import Foundation

/// Transient state of dictation audio playback.
public struct DictationPlaybackState: Sendable, Equatable {
    public let isPlaying: Bool
    public let currentTime: TimeInterval
    public let duration: TimeInterval

    public init(isPlaying: Bool, currentTime: TimeInterval, duration: TimeInterval) {
        self.isPlaying = isPlaying
        self.currentTime = currentTime
        self.duration = duration
    }
}

/// Dictation audio playback. Only one file plays at a time; the UI polls `playbackState()` to drive progress display.
public protocol DictationAudioPlaybackPort: Sendable {
    /// Toggle play / pause; when url differs from the current file, plays the new file from the start, and can be replayed immediately after finishing.
    /// Returns nil when the file cannot be loaded (current playback is stopped).
    @discardableResult
    func togglePlayback(url: URL) -> DictationPlaybackState?
    /// Seek to the given time; the same file keeps its play / pause state, and a new file is only loaded without autoplay.
    /// The time is clamped to the valid range; returns nil when the file cannot be loaded (current playback is stopped).
    @discardableResult
    func seekPlayback(url: URL, to time: TimeInterval) -> DictationPlaybackState?
    /// Stop and unload the current file.
    func stopPlayback()
    /// Current state; nil when no file is loaded.
    func playbackState() -> DictationPlaybackState?
}
