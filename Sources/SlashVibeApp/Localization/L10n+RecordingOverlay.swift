import Foundation

extension L10n {
    /// Typed accessors for the `RecordingOverlay` catalog.
    enum RecordingOverlay {
        static var pastePrefix: String { String(localized: LocalizedStringResource("pastePrefix", table: "RecordingOverlay", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var pasteSuffix: String { String(localized: LocalizedStringResource("pasteSuffix", table: "RecordingOverlay", locale: AppLocale.resolutionLocale, bundle: .main)) }

        static var captureHint: String { String(localized: LocalizedStringResource("captureHint", table: "RecordingOverlay", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var thinking: String { String(localized: LocalizedStringResource("thinking", table: "RecordingOverlay", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var tryAgain: String { String(localized: LocalizedStringResource("tryAgain", table: "RecordingOverlay", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var recording: String { String(localized: LocalizedStringResource("recording", table: "RecordingOverlay", locale: AppLocale.resolutionLocale, bundle: .main)) }
    }
}
