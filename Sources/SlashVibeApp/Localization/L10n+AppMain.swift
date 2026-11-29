import Foundation

/// Typed accessors for the `AppMain` catalog. Key literals are for Xcode extraction;
/// coverage is guarded in both directions by `Scripts/checks/check_localization.sh`.
extension L10n {
    enum AppMain {
        static var hostAccountFallback: String {
            String(localized: LocalizedStringResource("hostAccount.fallback", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostFooterAbout: String {
            String(localized: LocalizedStringResource("hostFooter.about", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostFooterAboutTagline: String {
            String(localized: LocalizedStringResource("hostFooter.aboutTagline", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostFooterAccount: String {
            String(localized: LocalizedStringResource("hostFooter.account", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostFooterFeedback: String {
            String(localized: LocalizedStringResource("hostFooter.feedback", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostFooterLogout: String {
            String(localized: LocalizedStringResource("hostFooter.logout", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostFooterLogoutFailed: String {
            String(localized: LocalizedStringResource("hostFooter.logoutFailed", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostFooterSettings: String {
            String(localized: LocalizedStringResource("hostFooter.settings", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostNavDictionary: String {
            String(localized: LocalizedStringResource("hostNav.dictionary", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostNavHome: String {
            String(localized: LocalizedStringResource("hostNav.home", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostNavRecords: String {
            String(localized: LocalizedStringResource("hostNav.records", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostSettingsAgentIntegration: String {
            String(localized: LocalizedStringResource("hostSettings.agentIntegration", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostSettingsDevice: String {
            String(localized: LocalizedStringResource("hostSettings.device", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostSettingsGeneral: String {
            String(localized: LocalizedStringResource("hostSettings.general", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostSettingsTitle: String {
            String(localized: LocalizedStringResource("hostSettings.title", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hostSettingsVoice: String {
            String(localized: LocalizedStringResource("hostSettings.voice", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var settingsLocale: String {
            String(localized: LocalizedStringResource("settings.locale", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var settingsLocaleEn: String {
            String(localized: LocalizedStringResource("settings.locale.en", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var settingsLocaleHint: String {
            String(localized: LocalizedStringResource("settings.localeHint", table: "AppMain", locale: AppLocale.resolutionLocale, bundle: .main))
        }
    }
}
