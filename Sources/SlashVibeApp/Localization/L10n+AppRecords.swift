import Foundation

/// Typed accessors for the `AppRecords` catalog. Key literals are for Xcode extraction;
/// coverage is guarded in both directions by `Scripts/checks/check_localization.sh`.
extension L10n {
    enum AppRecords {
        static var recordsBadgePolishFailed: String {
            String(localized: LocalizedStringResource("records.badge.polishFailed", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsBadgePolished: String {
            String(localized: LocalizedStringResource("records.badge.polished", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsBadgeNoChanges: String {
            String(localized: LocalizedStringResource("records.badge.noChanges", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsBadgePolishDisabled: String {
            String(localized: LocalizedStringResource("records.badge.polishDisabled", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsCardExpand: String {
            String(localized: LocalizedStringResource("records.card.expand", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsCardCollapse: String {
            String(localized: LocalizedStringResource("records.card.collapse", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsPlaybackCloseAccessibility: String {
            String(localized: LocalizedStringResource("records.playback.closeAccessibility", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsPlaybackReturnAccessibility: String {
            String(localized: LocalizedStringResource("records.playback.returnAccessibility", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsClearAll: String {
            String(localized: LocalizedStringResource("records.clearAll", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsClearAllConfirmAction: String {
            String(localized: LocalizedStringResource("records.clearAll.confirm.action", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsClearAllConfirmCancel: String {
            String(localized: LocalizedStringResource("records.clearAll.confirm.cancel", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func recordsClearAllConfirmMessage(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("records.clearAll.confirm.message", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var recordsClearAllConfirmTitle: String {
            String(localized: LocalizedStringResource("records.clearAll.confirm.title", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsClearSearch: String {
            String(localized: LocalizedStringResource("records.clearSearch", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func recordsCountMany(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("records.count.many", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var recordsCountOne: String {
            String(localized: LocalizedStringResource("records.count.one", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsDeleteAccessibility: String {
            String(localized: LocalizedStringResource("records.delete.accessibility", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsDeleteMenu: String {
            String(localized: LocalizedStringResource("records.delete.menu", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsEmptyTitle: String {
            String(localized: LocalizedStringResource("records.empty.title", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func recordsNoMatchesTitle(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("records.noMatches.title", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var recordsPauseAccessibility: String {
            String(localized: LocalizedStringResource("records.pause.accessibility", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsPlayAccessibility: String {
            String(localized: LocalizedStringResource("records.play.accessibility", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsSeekAccessibility: String {
            String(localized: LocalizedStringResource("records.seek.accessibility", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsRetryAction: String {
            String(localized: LocalizedStringResource("records.retry.action", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }
        static var recordsRetryRunning: String {
            String(localized: LocalizedStringResource("records.retry.running", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsRowEmptyRecordingPlaceholder: String {
            String(localized: LocalizedStringResource("records.row.emptyRecordingPlaceholder", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsRowFailedPlaceholder: String {
            String(localized: LocalizedStringResource("records.row.failedPlaceholder", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsRowRecognitionInterruptedPlaceholder: String {
            String(localized: LocalizedStringResource("records.row.recognitionInterruptedPlaceholder", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsRowTooShortPlaceholder: String {
            String(localized: LocalizedStringResource("records.row.tooShortPlaceholder", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func recordsSearchCount(_ arg0: Int, _ arg1: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("records.searchCount", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0, arg1]
        )
        }

        static var recordsSearchPlaceholder: String {
            String(localized: LocalizedStringResource("records.searchPlaceholder", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsDetailOriginal: String {
            String(localized: LocalizedStringResource("records.detail.original", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsDetailOriginalHint: String {
            String(localized: LocalizedStringResource("records.detail.originalHint", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsOriginalMatchesDelivery: String {
            String(localized: LocalizedStringResource("records.original.matchesDelivery", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsEmptyRecordingHint: String {
            String(localized: LocalizedStringResource("records.emptyRecording.hint", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsStatusEmptyRecording: String {
            String(localized: LocalizedStringResource("records.status.emptyRecording", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsStatusFailed: String {
            String(localized: LocalizedStringResource("records.status.failed", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsStatusRecognitionInterrupted: String {
            String(localized: LocalizedStringResource("records.status.recognitionInterrupted", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsStatusTooShort: String {
            String(localized: LocalizedStringResource("records.status.tooShort", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsToastClearFailed: String {
            String(localized: LocalizedStringResource("records.toast.clearFailed", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsToastAudioUnavailable: String {
            String(localized: LocalizedStringResource("records.toast.audioUnavailable", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsToastCleared: String {
            String(localized: LocalizedStringResource("records.toast.cleared", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsToastCopied: String {
            String(localized: LocalizedStringResource("records.toast.copied", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsToastDeleteFailed: String {
            String(localized: LocalizedStringResource("records.toast.deleteFailed", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsToastDeleted: String {
            String(localized: LocalizedStringResource("records.toast.deleted", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsToastRetryFailed: String {
            String(localized: LocalizedStringResource("records.toast.retryFailed", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var recordsToastRetrySucceeded: String {
            String(localized: LocalizedStringResource("records.toast.retrySucceeded", table: "AppRecords", locale: AppLocale.resolutionLocale, bundle: .main))
        }
    }
}
