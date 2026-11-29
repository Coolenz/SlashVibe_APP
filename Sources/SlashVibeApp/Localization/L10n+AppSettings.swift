import Foundation

/// Typed accessors for the `AppSettings` catalog. Key literals are for Xcode extraction;
/// coverage is guarded in both directions by `Scripts/checks/check_localization.sh`.
extension L10n {
    enum AppSettings {
        static var settingsAppVersion: String {
            String(localized: LocalizedStringResource("settings.appVersion", table: "AppSettings", locale: AppLocale.resolutionLocale, bundle: .main))
        }
    }
}
