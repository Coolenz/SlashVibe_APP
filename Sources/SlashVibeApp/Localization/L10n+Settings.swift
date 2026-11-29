import Foundation

extension L10n {
    /// Typed accessors for the `Settings` catalog (permissions page).
    enum Settings {
        static var accessibilityTitle: String { String(localized: LocalizedStringResource("permission.accessibility.title", table: "Settings", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var accessibilitySubtitle: String { String(localized: LocalizedStringResource("permission.accessibility.subtitle", table: "Settings", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var microphoneTitle: String { String(localized: LocalizedStringResource("permission.microphone.title", table: "Settings", locale: AppLocale.resolutionLocale, bundle: .main)) }
    }
}
