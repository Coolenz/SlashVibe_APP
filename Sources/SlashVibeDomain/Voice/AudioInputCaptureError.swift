import Foundation

/// Domain reason for a mid-capture failure; the capture stream of `AudioInputSource` ends with it.
public enum AudioInputCaptureError: Error, LocalizedError, Sendable, Equatable {
    /// The engine stopped due to a macOS audio configuration change: the default input device changed, or the capture device was removed
    /// (AVAudioEngine.h "AVAudioEngineConfigurationChangeNotification").
    case interruptedByConfigurationChange

    public var errorDescription: String? {
        switch self {
        case .interruptedByConfigurationChange:
            return "The audio engine stopped because the audio configuration changed."
        }
    }
}
