import Foundation

/// Typed accessors for the `AppDictionary` catalog. Key literals are for Xcode extraction;
/// coverage is guarded in both directions by `Scripts/checks/check_localization.sh`.
extension L10n {
    enum AppDictionary {
        static func dictionaryImportConfirmAction(_ arg0: Int) -> String {
            String(format: String(localized: LocalizedStringResource("dictionary.import.confirmAction", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)), locale: AppLocale.resolutionLocale, arguments: [arg0])
        }

        static func dictionaryImportSelectionOverCapacity(_ arg0: Int) -> String {
            String(format: String(localized: LocalizedStringResource("dictionary.import.selectionOverCapacity", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)), locale: AppLocale.resolutionLocale, arguments: [arg0])
        }

        static func dictionaryImportPreviewCount(_ arg0: Int, _ arg1: Int) -> String {
            String(format: String(localized: LocalizedStringResource("dictionary.import.previewCount", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)), locale: AppLocale.resolutionLocale, arguments: [arg0, arg1])
        }

        static var dictionaryImportSelectionDuplicatesChanged: String {
            String(localized: LocalizedStringResource("dictionary.import.selectionDuplicatesChanged", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFileErrorUnsupported: String {
            String(localized: LocalizedStringResource("dictionary.import.fileError.unsupported", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFileErrorInvalidCSV: String {
            String(localized: LocalizedStringResource("dictionary.import.fileError.invalidCSV", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryClearSearch: String {
            String(localized: LocalizedStringResource("dictionary.clearSearch", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryDeleteAccessibility(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.delete.accessibility", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryEditAccessibility(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.edit.accessibility", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryEditorSaving: String {
            String(localized: LocalizedStringResource("dictionary.editor.saving", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorAddAction: String {
            String(localized: LocalizedStringResource("dictionary.editor.addAction", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorAddTitle: String {
            String(localized: LocalizedStringResource("dictionary.editor.addTitle", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorCancel: String {
            String(localized: LocalizedStringResource("dictionary.editor.cancel", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorEditTitle: String {
            String(localized: LocalizedStringResource("dictionary.editor.editTitle", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorLabel: String {
            String(localized: LocalizedStringResource("dictionary.editor.label", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorPlaceholder: String {
            String(localized: LocalizedStringResource("dictionary.editor.placeholder", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorSaveAction: String {
            String(localized: LocalizedStringResource("dictionary.editor.saveAction", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEmptyAction: String {
            String(localized: LocalizedStringResource("dictionary.empty.action", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEmptyImportAction: String {
            String(localized: LocalizedStringResource("dictionary.empty.importAction", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryImportBadgeDuplicates(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.badgeDuplicates", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryImportBadgeNew(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.badgeNew", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryImportBadgeOverLimit(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.badgeOverLimit", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryImportBadgeTooLong(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.badgeTooLong", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryImportBack: String {
            String(localized: LocalizedStringResource("dictionary.import.back", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportChooseFile: String {
            String(localized: LocalizedStringResource("dictionary.import.chooseFile", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportDoneAction: String {
            String(localized: LocalizedStringResource("dictionary.import.doneAction", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorDuplicateTitle: String {
            String(localized: LocalizedStringResource("dictionary.editor.duplicateTitle", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEditorDuplicateHint: String {
            String(localized: LocalizedStringResource("dictionary.editor.duplicateHint", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryImportDoneNowHas(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.doneNowHas", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryImportDoneSkippedDuplicates(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.doneSkippedDuplicates", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryImportDoneSkippedOverLimit(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.doneSkippedOverLimit", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryImportDoneSkippedTooLong(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.doneSkippedTooLong", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryImportDoneTitleOne: String {
            String(localized: LocalizedStringResource("dictionary.import.doneTitle.one", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryImportDoneTitleMany(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.doneTitle.many", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryImportDropTitle: String {
            String(localized: LocalizedStringResource("dictionary.import.dropTitle", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportEntryButton: String {
            String(localized: LocalizedStringResource("dictionary.import.entryButton", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFileErrorEmpty: String {
            String(localized: LocalizedStringResource("dictionary.import.fileError.empty", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFileErrorUnreadable: String {
            String(localized: LocalizedStringResource("dictionary.import.fileError.unreadable", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFormatIntro: String {
            String(localized: LocalizedStringResource("dictionary.import.formatIntro", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFormatLink: String {
            String(localized: LocalizedStringResource("dictionary.import.formatLink", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFormatNoteDuplicates: String {
            String(localized: LocalizedStringResource("dictionary.import.formatNoteDuplicates", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFormatNoteEmptyLines: String {
            String(localized: LocalizedStringResource("dictionary.import.formatNoteEmptyLines", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportFormatTitle: String {
            String(localized: LocalizedStringResource("dictionary.import.formatTitle", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportImportActionNoNew: String {
            String(localized: LocalizedStringResource("dictionary.import.importAction.noNew", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryImportImportAction(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.importAction", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryImportImporting: String {
            String(localized: LocalizedStringResource("dictionary.import.importing", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryImportLinesCount(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.linesCount", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryImportLimitsNote(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.limitsNote", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryImportLoadSample: String {
            String(localized: LocalizedStringResource("dictionary.import.loadSample", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportOr: String {
            String(localized: LocalizedStringResource("dictionary.import.or", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryImportProgressOf(_ arg0: Int, _ arg1: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.progressOf", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0, arg1]
        )
        }

        static func dictionaryImportReviewNote(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.import.reviewNote", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryImportReviewTitle: String {
            String(localized: LocalizedStringResource("dictionary.import.reviewTitle", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportSubtitle: String {
            String(localized: LocalizedStringResource("dictionary.import.subtitle", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportTagDuplicate: String {
            String(localized: LocalizedStringResource("dictionary.import.tagDuplicate", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportTagNew: String {
            String(localized: LocalizedStringResource("dictionary.import.tagNew", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportTagOverLimit: String {
            String(localized: LocalizedStringResource("dictionary.import.tagOverLimit", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportTagTooLong: String {
            String(localized: LocalizedStringResource("dictionary.import.tagTooLong", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryImportTitle: String {
            String(localized: LocalizedStringResource("dictionary.import.title", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryEmptyTitle: String {
            String(localized: LocalizedStringResource("dictionary.empty.title", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryErrorDuplicate: String {
            String(localized: LocalizedStringResource("dictionary.error.duplicate", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryErrorEmpty: String {
            String(localized: LocalizedStringResource("dictionary.error.empty", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryErrorLimit(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.error.limit", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryErrorPersistence: String {
            String(localized: LocalizedStringResource("dictionary.error.persistence", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryErrorTooLong(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.error.tooLong", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryNewWord: String {
            String(localized: LocalizedStringResource("dictionary.newWord", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryNoMatchesAction: String {
            String(localized: LocalizedStringResource("dictionary.noMatches.action", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryNoMatchesTitle(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.noMatches.title", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionarySearchCount(_ arg0: Int, _ arg1: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.searchCount", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0, arg1]
        )
        }

        static var dictionarySearchPlaceholder: String {
            String(localized: LocalizedStringResource("dictionary.searchPlaceholder", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryToastAdded(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.toast.added", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryToastDeleted(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.toast.deleted", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryToastImportedOne: String {
            String(localized: LocalizedStringResource("dictionary.toast.imported.one", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryToastImportedMany(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.toast.imported.many", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryToastRestored(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.toast.restored", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryToastSaveFailed: String {
            String(localized: LocalizedStringResource("dictionary.toast.saveFailed", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var dictionaryToastUndo: String {
            String(localized: LocalizedStringResource("dictionary.toast.undo", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func dictionaryToastUpdated(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.toast.updated", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func dictionaryWordCountMany(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("dictionary.wordCount.many", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var dictionaryWordCountOne: String {
            String(localized: LocalizedStringResource("dictionary.wordCount.one", table: "AppDictionary", locale: AppLocale.resolutionLocale, bundle: .main))
        }
    }
}
