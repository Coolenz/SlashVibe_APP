import Foundation

/// Typed accessors for the `AppVoice` catalog. Key literals are for Xcode extraction;
/// coverage is guarded in both directions by `Scripts/checks/check_localization.sh`.
extension L10n {
    enum AppVoice {
        static var voiceAppContextAXHint: String {
            String(localized: LocalizedStringResource("voice.appContextAXHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceAppContextAXTitle: String {
            String(localized: LocalizedStringResource("voice.appContextAXTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceAppContextOCRHint: String {
            String(localized: LocalizedStringResource("voice.appContextOCRHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceAppContextOCRTitle: String {
            String(localized: LocalizedStringResource("voice.appContextOCRTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceAppContextTitle: String {
            String(localized: LocalizedStringResource("voice.appContextTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceAsrModelTitle: String {
            String(localized: LocalizedStringResource("voice.asrModelTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceChange: String {
            String(localized: LocalizedStringResource("voice.change", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceClipboardHistoryHint: String {
            String(localized: LocalizedStringResource("voice.clipboardHistoryHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceClipboardHistoryTitle: String {
            String(localized: LocalizedStringResource("voice.clipboardHistoryTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceChangeSub: String {
            String(localized: LocalizedStringResource("voice.changeSub", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceCurrentSection: String {
            String(localized: LocalizedStringResource("voice.currentSection", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceLanguageAuto: String {
            String(localized: LocalizedStringResource("voice.languageAuto", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceLanguageTitle: String {
            String(localized: LocalizedStringResource("voice.languageTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceMicrophoneAutomatic: String {
            String(localized: LocalizedStringResource("voice.microphone.automatic", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceMicrophoneAutomaticHint: String {
            String(localized: LocalizedStringResource("voice.microphone.automaticHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceMicrophonePreferDevice: String {
            String(localized: LocalizedStringResource("voice.microphone.preferDevice", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceMicrophonePreferDeviceHint: String {
            String(localized: LocalizedStringResource("voice.microphone.preferDeviceHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceMicrophoneSystemOnly: String {
            String(localized: LocalizedStringResource("voice.microphone.systemOnly", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceMicrophoneSystemOnlyHint: String {
            String(localized: LocalizedStringResource("voice.microphone.systemOnlyHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceModelDefault: String {
            String(localized: LocalizedStringResource("voice.modelDefault", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voicePolishHint: String {
            String(localized: LocalizedStringResource("voice.polishHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voicePolishModelTitle: String {
            String(localized: LocalizedStringResource("voice.polishModelTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voicePolishTitle: String {
            String(localized: LocalizedStringResource("voice.polishTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSampleRateTitle: String {
            String(localized: LocalizedStringResource("voice.sampleRateTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSceneHint: String {
            String(localized: LocalizedStringResource("voice.sceneHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSceneTitle: String {
            String(localized: LocalizedStringResource("voice.sceneTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSceneNameAi: String {
            String(localized: LocalizedStringResource("voice.sceneNameAi", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSceneNameEmail: String {
            String(localized: LocalizedStringResource("voice.sceneNameEmail", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSceneNameOther: String {
            String(localized: LocalizedStringResource("voice.sceneNameOther", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSceneNamePersonalChat: String {
            String(localized: LocalizedStringResource("voice.sceneNamePersonalChat", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSceneNameWorkIm: String {
            String(localized: LocalizedStringResource("voice.sceneNameWorkIm", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceStyleLevelCasual: String {
            String(localized: LocalizedStringResource("voice.styleLevelCasual", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceStyleLevelExcited: String {
            String(localized: LocalizedStringResource("voice.styleLevelExcited", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceStyleLevelFormal: String {
            String(localized: LocalizedStringResource("voice.styleLevelFormal", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceStyleLevelStructured: String {
            String(localized: LocalizedStringResource("voice.styleLevelStructured", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceStyleLevelTitle: String {
            String(localized: LocalizedStringResource("voice.styleLevelTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceStyleLevelVerycasual: String {
            String(localized: LocalizedStringResource("voice.styleLevelVerycasual", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceOtherSection: String {
            String(localized: LocalizedStringResource("voice.otherSection", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voicePolishSection: String {
            String(localized: LocalizedStringResource("voice.polishSection", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceRecognitionSection: String {
            String(localized: LocalizedStringResource("voice.recognitionSection", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceScreenContextSection: String {
            String(localized: LocalizedStringResource("voice.screenContextSection", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSubVal: String {
            String(localized: LocalizedStringResource("voice.subVal", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSubscription: String {
            String(localized: LocalizedStringResource("voice.subscription", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceSubtitle: String {
            String(localized: LocalizedStringResource("voice.subtitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceTitle: String {
            String(localized: LocalizedStringResource("voice.title", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceUsage: String {
            String(localized: LocalizedStringResource("voice.usage", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func voiceUsageHoursFormat(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("voice.usageHoursFormat", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static func voiceUsageHoursMinutesFormat(_ arg0: Int, _ arg1: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("voice.usageHoursMinutesFormat", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0, arg1]
        )
        }

        static func voiceUsageMinutesFormat(_ arg0: Int) -> String {
            String(
            format: String(localized: LocalizedStringResource("voice.usageMinutesFormat", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var voiceUsageZero: String {
            String(localized: LocalizedStringResource("voice.usageZero", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceEngineTitle: String {
            String(localized: LocalizedStringResource("voice.engineTitle", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceEngineCloud: String {
            String(localized: LocalizedStringResource("voice.engineCloud", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceEngineCloudSignInHint: String {
            String(localized: LocalizedStringResource("voice.engineCloudSignInHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceEngineCloudSignInWaiting: String {
            String(localized: LocalizedStringResource("voice.engineCloudSignInWaiting", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceEngineCloudSignInRequired: String {
            String(localized: LocalizedStringResource("voice.engineCloudSignInRequired", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var voiceEngineCustomHint: String {
            String(localized: LocalizedStringResource("voice.engineCustomHint", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func voiceEnginePluginDisabled(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("voice.enginePluginDisabledFormat", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }

        static var voiceEnginePluginUnavailable: String {
            String(localized: LocalizedStringResource("voice.enginePluginUnavailable", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func voiceEnginePluginSettings(_ arg0: String) -> String {
            String(
            format: String(localized: LocalizedStringResource("voice.enginePluginSettingsFormat", table: "AppVoice", locale: AppLocale.resolutionLocale, bundle: .main)),
            locale: AppLocale.resolutionLocale,
            arguments: [arg0]
        )
        }
    }
}
