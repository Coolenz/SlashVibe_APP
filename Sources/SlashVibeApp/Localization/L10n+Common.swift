import Foundation

extension L10n {
    /// Typed accessors for the `Common` catalog.
    enum Common {
        static var appName: String { String(localized: LocalizedStringResource("app.name", table: "Common", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var ready: String { String(localized: LocalizedStringResource("status.ready", table: "Common", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var openHome: String { String(localized: LocalizedStringResource("action.openHome", table: "Common", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var actionCopy: String { String(localized: LocalizedStringResource("action.copy", table: "Common", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var actionClose: String { String(localized: LocalizedStringResource("action.close", table: "Common", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var showPassword: String { String(localized: LocalizedStringResource("action.showPassword", table: "Common", locale: AppLocale.resolutionLocale, bundle: .main)) }
        static var hidePassword: String { String(localized: LocalizedStringResource("action.hidePassword", table: "Common", locale: AppLocale.resolutionLocale, bundle: .main)) }
    }
}
