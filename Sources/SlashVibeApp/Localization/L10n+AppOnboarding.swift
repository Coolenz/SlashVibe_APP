import Foundation

/// Typed accessors for the `AppOnboarding` catalog. Key literals are for Xcode extraction;
/// coverage is guarded in both directions by `Scripts/checks/check_localization.sh`.
extension L10n {
    enum AppOnboarding {
        static var onboardingAgentAutoDisabled: String {
            String(localized: LocalizedStringResource("onboarding.agent.autoDisabled", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentClaudeCodeCliAbsent: String {
            String(localized: LocalizedStringResource("onboarding.agent.claudeCode.cliAbsent", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentClaudeCodeHint: String {
            String(localized: LocalizedStringResource("onboarding.agent.claudeCode.hint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentCodexCliAbsent: String {
            String(localized: LocalizedStringResource("onboarding.agent.codex.cliAbsent", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentCodexHint: String {
            String(localized: LocalizedStringResource("onboarding.agent.codex.hint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentCodexHooksDisabled: String {
            String(localized: LocalizedStringResource("onboarding.agent.codex.hooksDisabled", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentCodexTrustHow: String {
            String(localized: LocalizedStringResource("onboarding.agent.codex.trustHow", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentCodexTrustPending: String {
            String(localized: LocalizedStringResource("onboarding.agent.codex.trustPending", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentCodexTrustRetry: String {
            String(localized: LocalizedStringResource("onboarding.agent.codex.trustRetry", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentErrorGeneric: String {
            String(localized: LocalizedStringResource("onboarding.agent.error.generic", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentOpenCodePluginConflict: String {
            String(localized: LocalizedStringResource("onboarding.agent.openCode.pluginConflict", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentSubtitle: String {
            String(localized: LocalizedStringResource("onboarding.agent.subtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentTitle: String {
            String(localized: LocalizedStringResource("onboarding.agent.title", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentTrustGuideStep1: String {
            String(localized: LocalizedStringResource("onboarding.agent.trustGuide.step1", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentTrustGuideStep2: String {
            String(localized: LocalizedStringResource("onboarding.agent.trustGuide.step2", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingAgentTrustGuideStep3: String {
            String(localized: LocalizedStringResource("onboarding.agent.trustGuide.step3", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingHotkeyDone: String {
            String(localized: LocalizedStringResource("onboarding.hotkey.done", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingHotkeyResultTitle: String {
            String(localized: LocalizedStringResource("onboarding.hotkey.resultTitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingHotkeySkip: String {
            String(localized: LocalizedStringResource("onboarding.hotkey.skip", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingHotkeyStateIdle: String {
            String(localized: LocalizedStringResource("onboarding.hotkey.state.idle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingHotkeyStateRecording: String {
            String(localized: LocalizedStringResource("onboarding.hotkey.state.recording", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingHotkeyStateTranscribing: String {
            String(localized: LocalizedStringResource("onboarding.hotkey.state.transcribing", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingHotkeySubtitle: String {
            String(localized: LocalizedStringResource("onboarding.hotkey.subtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingHotkeyTitle: String {
            String(localized: LocalizedStringResource("onboarding.hotkey.title", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingNavBack: String {
            String(localized: LocalizedStringResource("onboarding.nav.back", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingNavContinue: String {
            String(localized: LocalizedStringResource("onboarding.nav.continue", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingNavGetStarted: String {
            String(localized: LocalizedStringResource("onboarding.nav.getStarted", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsAccessibilityHint: String {
            String(localized: LocalizedStringResource("onboarding.permissions.accessibility.hint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsAccessibilityTitle: String {
            String(localized: LocalizedStringResource("onboarding.permissions.accessibility.title", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsActionEnable: String {
            String(localized: LocalizedStringResource("onboarding.permissions.action.enable", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsActionGrant: String {
            String(localized: LocalizedStringResource("onboarding.permissions.action.grant", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsActionOpenSettings: String {
            String(localized: LocalizedStringResource("onboarding.permissions.action.openSettings", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsBadgeOptional: String {
            String(localized: LocalizedStringResource("onboarding.permissions.badge.optional", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsBadgeRequired: String {
            String(localized: LocalizedStringResource("onboarding.permissions.badge.required", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsErrorDenied: String {
            String(localized: LocalizedStringResource("onboarding.permissions.error.denied", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsErrorOneShot: String {
            String(localized: LocalizedStringResource("onboarding.permissions.error.oneShot", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsMicrophoneHint: String {
            String(localized: LocalizedStringResource("onboarding.permissions.microphone.hint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsMicrophoneTitle: String {
            String(localized: LocalizedStringResource("onboarding.permissions.microphone.title", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsScreenRecordingHint: String {
            String(localized: LocalizedStringResource("onboarding.permissions.screenRecording.hint", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsScreenRecordingRestart: String {
            String(localized: LocalizedStringResource("onboarding.permissions.screenRecording.restart", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsScreenRecordingRestartNote: String {
            String(localized: LocalizedStringResource("onboarding.permissions.screenRecording.restartNote", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsScreenRecordingTitle: String {
            String(localized: LocalizedStringResource("onboarding.permissions.screenRecording.title", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsSubtitle: String {
            String(localized: LocalizedStringResource("onboarding.permissions.subtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingPermissionsTitle: String {
            String(localized: LocalizedStringResource("onboarding.permissions.title", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingSummaryAgentIntegration: String {
            String(localized: LocalizedStringResource("onboarding.summary.agentIntegration", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingSummaryHotkey: String {
            String(localized: LocalizedStringResource("onboarding.summary.hotkey", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingSummaryPermissions: String {
            String(localized: LocalizedStringResource("onboarding.summary.permissions", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingSummarySubtitle: String {
            String(localized: LocalizedStringResource("onboarding.summary.subtitle", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingSummaryTitle: String {
            String(localized: LocalizedStringResource("onboarding.summary.title", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingSummaryValueDone: String {
            String(localized: LocalizedStringResource("onboarding.summary.value.done", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingSummaryValueOn: String {
            String(localized: LocalizedStringResource("onboarding.summary.value.on", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var onboardingSummaryValueSkipped: String {
            String(localized: LocalizedStringResource("onboarding.summary.value.skipped", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var settingsGeneralRerunOnboarding: String {
            String(localized: LocalizedStringResource("settings.general.rerunOnboarding", table: "AppOnboarding", locale: AppLocale.resolutionLocale, bundle: .main))
        }
    }
}
