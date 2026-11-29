import Foundation

/// While dictation capture occupies the device microphone, reports the start and stop of capture to the device, which plays a cue sound accordingly.
/// Start and stop are called in pairs, and an implementation may rely on a corresponding start having occurred before every stop.
/// Neither method may block capture: the implementation queues delivery itself, and failures are not passed back to the capture thread.
public protocol DictationRecordingCuePort: Sendable {
    /// Capture on the device microphone has been opened.
    func recordingStarted() async
    /// This capture has stopped.
    func recordingStopped() async
}
