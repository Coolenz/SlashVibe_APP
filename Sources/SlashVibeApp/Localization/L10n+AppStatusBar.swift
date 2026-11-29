import Foundation

/// Typed accessors for the `AppStatusBar` catalog. Key literals are for Xcode extraction;
/// coverage is guarded in both directions by `Scripts/checks/check_localization.sh`.
extension L10n {
    enum AppStatusBar {
        static var menuHelp: String {
            String(localized: LocalizedStringResource("menu.help", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var menuSettings: String {
            String(localized: LocalizedStringResource("menu.settings", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var menuEmoji: String {
            String(localized: LocalizedStringResource("menu.emoji", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var menuDevelopment: String {
            String(localized: LocalizedStringResource("menu.development", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var menuPreview: String {
            String(localized: LocalizedStringResource("menu.preview", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var batteryUnavailable: String {
            String(localized: LocalizedStringResource("battery.unavailable", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var menuDiagnostics: String {
            String(localized: LocalizedStringResource("menu.diagnostics", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var menuPrivacy: String {
            String(localized: LocalizedStringResource("menu.privacy", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var menuQuit: String {
            String(localized: LocalizedStringResource("menu.quit", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverCredentialMissing: String {
            String(localized: LocalizedStringResource("popover.credentialMissing", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverFinalizing: String {
            String(localized: LocalizedStringResource("popover.finalizing", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverLanguageAuto: String {
            String(localized: LocalizedStringResource("popover.language.auto", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverNoTranscript: String {
            String(localized: LocalizedStringResource("popover.noTranscript", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverOpenMainWindow: String {
            String(localized: LocalizedStringResource("popover.openMainWindow", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverPanelTitle: String {
            String(localized: LocalizedStringResource("popover.panelTitle", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverRecordStart: String {
            String(localized: LocalizedStringResource("popover.recordStart", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverRecordStop: String {
            String(localized: LocalizedStringResource("popover.recordStop", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverSectionTranscript: String {
            String(localized: LocalizedStringResource("popover.section.transcript", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverSessionConnecting: String {
            String(localized: LocalizedStringResource("popover.session.connecting", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverSessionFinalizing: String {
            String(localized: LocalizedStringResource("popover.session.finalizing", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverSessionIdle: String {
            String(localized: LocalizedStringResource("popover.session.idle", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverSessionPreparing: String {
            String(localized: LocalizedStringResource("popover.session.preparing", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverSessionRecording: String {
            String(localized: LocalizedStringResource("popover.session.recording", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverTransportConnecting: String {
            String(localized: LocalizedStringResource("popover.transport.connecting", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverTransportDegraded: String {
            String(localized: LocalizedStringResource("popover.transport.degraded", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverTransportDisconnected: String {
            String(localized: LocalizedStringResource("popover.transport.disconnected", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverTransportDiscovering: String {
            String(localized: LocalizedStringResource("popover.transport.discovering", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverTransportFailed: String {
            String(localized: LocalizedStringResource("popover.transport.failed", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var popoverTransportReady: String {
            String(localized: LocalizedStringResource("popover.transport.ready", table: "AppStatusBar", locale: AppLocale.resolutionLocale, bundle: .main))
        }
    }
}
