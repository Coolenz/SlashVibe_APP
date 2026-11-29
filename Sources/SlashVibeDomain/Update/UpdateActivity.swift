import Foundation

/// Mutually exclusive update activity. Software update and device firmware OTA cannot run at the same time
/// (download bandwidth and the exclusive hardware session would undermine each other); neither starts during recording/transcription.
public enum UpdateActivityKind: String, Codable, Sendable, Equatable {
    case softwareUpdate
    case deviceFirmware
}

public enum UpdateActivityConflictError: Error, Sendable, Equatable, LocalizedError {
    /// Another kind of update activity holds the exclusion.
    case busy(with: UpdateActivityKind)
    /// Recording/transcription in progress.
    case voiceBusy

    public var errorDescription: String? {
        switch self {
        case .busy(let kind):
            "Another update is in progress (\(kind.rawValue)); try again after it finishes."
        case .voiceBusy:
            "Recording or transcription is in progress; updates are postponed."
        }
    }
}
