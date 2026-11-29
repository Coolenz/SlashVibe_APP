import Foundation

extension L10n {
    /// Typed accessors for the `StatusBar` catalog (old panel).
    enum StatusBar {
        static var panelTitle: String { String(localized: LocalizedStringResource("panel.title", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var status: String { String(localized: LocalizedStringResource("panel.status", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var transcript: String { String(localized: LocalizedStringResource("panel.transcript", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var monitor: String { String(localized: LocalizedStringResource("panel.monitor", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var polish: String { String(localized: LocalizedStringResource("panel.polish", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var permissions: String { String(localized: LocalizedStringResource("panel.permissions", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var apiKey: String { String(localized: LocalizedStringResource("panel.apiKey", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var a11yStatusLabel: String { String(localized: LocalizedStringResource("a11y.status.label", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var a11yTranscriptLabel: String { String(localized: LocalizedStringResource("a11y.transcript.label", table: "StatusBar", locale: AppLocale.resolutionLocale, bundle: .main)) }
    }
}
