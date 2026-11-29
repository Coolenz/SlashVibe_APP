import SlashVibeDomain
import SwiftUI

extension DictationRecord {
    /// The four polish states of a delivered record. Failure takes precedence over changed; old records that only pass back changed can still be projected accurately.
    var recordsPolishPresentation: RecordsPolishPresentation? {
        guard status == .delivered else { return nil }
        if polishStatus == .failed {
            return .failed
        }
        if polishChanged == true {
            return .polished
        }
        if polishChanged == false {
            return .noChanges
        }
        return .disabled
    }

    var recordsOriginalPresentation: RecordsOriginalPresentation? {
        guard status == .delivered else { return nil }
        if recordsPolishPresentation == .polished {
            return .transcript(rawText)
        }
        return .matchesDelivery
    }

    /// Record state of a non-delivered record.
    var recordsStatusStyle: (text: String, color: Color)? {
        switch status {
        case .delivered:
            return nil
        case .failedPendingRetry:
            return (L10n.AppRecords.recordsStatusFailed, Theme.Colors.error)
        case .recognitionInterrupted:
            return (L10n.AppRecords.recordsStatusRecognitionInterrupted, Theme.Colors.waitOrange)
        case .emptyRecording:
            return (L10n.AppRecords.recordsStatusEmptyRecording, Theme.Colors.waitOrange)
        case .discardedTooShort:
            return (L10n.AppRecords.recordsStatusTooShort, Theme.Colors.inkMuted)
        }
    }
}


extension DictationRecord {
    var recordsDisplayText: String {
        switch status {
        case .delivered:
            polishedText ?? rawText
        case .failedPendingRetry:
            L10n.AppRecords.recordsRowFailedPlaceholder
        case .recognitionInterrupted:
            // An interrupted record may carry the first half of the text: show the text if there is text, and fall back to a placeholder hint if not
            rawText.isEmpty ? L10n.AppRecords.recordsRowRecognitionInterruptedPlaceholder : rawText
        case .emptyRecording:
            L10n.AppRecords.recordsRowEmptyRecordingPlaceholder
        case .discardedTooShort:
            L10n.AppRecords.recordsRowTooShortPlaceholder
        }
    }
}
