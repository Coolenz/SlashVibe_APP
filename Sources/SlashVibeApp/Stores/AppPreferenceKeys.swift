import Foundation

/// App-layer UserDefaults key registry: the single source of every preference key literal.
///
/// Rules (guarded by the preference hygiene check in `Scripts/checks/check-layer-boundaries.sh`):
/// - New App-layer preference keys must be declared here; business code only references the constants, and scattered string literals are forbidden.
/// - Production code names the UserDefaults standard singleton in one place only, `AppPreferenceStore` in Composition,
///   and everything else is injected that store. The one exception outside it is listed in the script's
///   DEFAULTS_STANDARD_ALLOWLIST (the one-time popup flag of Infrastructure's AccessibilityPermissionManager).
/// - Creating an independent defaults suite with suiteName is a test-only technique
///   (see Tests/SlashVibeTests/Support/EphemeralDefaults.swift) and must not appear in Sources/, with one exception:
///   `AppPreferenceStore` opens the domain a Debug launch names (`SLASHVIBE_DEBUG_PREFERENCES_DOMAIN`), the disposable
///   preferences of the end-to-end run. A release build never reads that variable.
///
/// Keys owned by `SlashVibeInfrastructure` live in its own registry, `InfrastructureStorageKeys`: they are the storage
/// schema of its adapters, and App code uses the adapter APIs rather than these names.
enum AppPreferenceKeys {
    /// UI language: en / zh-Hans. Compatible with the historical zh value.
    /// `app.previewLocale` is an old key with no remaining code references.
    enum Locale {
        static let selection = "app.locale"
    }

    #if DEBUG
    enum Debug {
        static let uiHotReloadEnvironment = "debug.uiHotReload.environment"
    }
    #endif

    enum Appearance {
        static let selection = "app.appearance"
    }

    /// Days to keep transcription records; 0 or unset = keep forever.
    enum Records {
        static let retentionDays = "records.retentionDays"
    }

    /// Whether the default value for launch at login has been applied (applied only once; the switch's own state follows the system login items).
    enum LaunchAtLogin {
        static let defaultApplied = "app.launchAtLogin.defaultApplied"
    }

    /// Identity of the update reminder bubble that was dismissed (UpdateBadgeNotice.identity); the same identity no longer pops up automatically.
    enum Update {
        static let snoozedNoticeIdentity = "update.notice.snoozedIdentity"
    }

    /// Firmware version cache, written by `UserDefaultsDeviceFirmwareVersionCache` in Composition.
    enum SoftwareUpdate {
        static let firmwareVersionRecord = "device.firmware.versionRecord.v1"
    }

    /// Developer mode: controls whether the engineering-level section in the settings page is shown.
    enum Developer {
        static let mode = "developer.mode"
    }

    /// Look-back days for home stats; values are 7 / 14 / 30, any other value is treated as 7.
    enum Dashboard {
        static let reviewDays = "dashboard.reviewDays"
    }

    /// Dictation microphones: `selectedDeviceUID` holds the policy (`DictationMicrophonePolicy`, a value that names no policy is a device
    /// identifier from before the policies existed); `macDeviceUID` is the Mac input device the Mac microphone means, nil for the default input.
    enum AudioInput {
        static let selectedDeviceUID = "audio.input.selectedDeviceUID"
        static let macDeviceUID = "audio.input.macDeviceUID"
    }

    /// Device speaker volume (slider position 0...1, default 0.25): when the host forwards plugin PCM, gain is converted with a square law.
    enum DeviceSpeaker {
        static let volume = "device.speaker.volume"
    }

    /// Device screen brightness (integer percentage 20...100): the value the host sends to the device; the coordinator reconciles delivery at startup
    /// and when the device connects. Default 20, same as the protocol's `wireDefaults`.
    enum DeviceScreen {
        static let brightness = "device.screen.brightness"
        static let defaultBrightness: UInt8 = 20
    }

    /// Speech settings snapshot (JSON encoding of SpeechSettingsSnapshot).
    enum SpeechSettings {
        static let configuration = "speech.settings.configuration"
    }

    /// Auto-add to dictionary (Settings > Speech): after pasting, see what the user changed and add misheard words to the dictionary. Treated as on when never set.
    enum Dictionary {
        static let autoLearnEnabled = "dictionary.autoLearn.enabled"
    }

    /// First-launch onboarding state, owned by `OnboardingStateStore`.
    enum Onboarding {
        static let completed = "onboarding.completed"
        static let pendingStep = "onboarding.pendingStep"
        static let accessibilityPrompted = "onboarding.accessibilityPrompted"
        static let tutorial = "onboarding.tutorial"
        static let outcome = "onboarding.outcome"
    }

    /// AgentIsland panel preferences.
    enum AgentIsland {
        /// Debug panel switch, Settings > Developer. Treated as off when never set.
        static let enabled = "agentIsland.enabled"
        static let peekSizeWidth = "agentIsland.peekSize.width"
        static let peekSizeHeight = "agentIsland.peekSize.height"
        static let showTasks = "agentIsland.showTasks"
    }

    /// Agent hook consent and the Grok Bot read-only source, owned by `HookIntegrationStore`.
    enum HookIntegration {
        static let enabledProviders = "agentIntegration.enabledProviders"
        static let grokBotEnabled = "agentIntegration.grokBotEnabled"
    }

    enum DeviceWindow {
        /// Simulated device switch, Settings > Developer. Treated as off when never set.
        static let enabled = "deviceWindow.enabled"
        /// The user has hidden the simulated device: it is not opened automatically on later launches. Treated as not hidden when never set.
        static let hiddenByUser = "deviceWindow.hiddenByUser"
        /// Simulated device microphone: the selected input device UID. No value when never selected; the device microphone is unavailable.
        static let microphoneUID = "deviceWindow.microphoneUID"
        /// Simulated device speaker: the selected output device UID. No value when never selected; the device speaker is silent.
        static let speakerUID = "deviceWindow.speakerUID"
        /// Simulated device screen zoom (1, 1.5, 2). Treated as 1 when never set.
        static let scale = "deviceWindow.scale"
    }

    /// Device Session list (Settings > Agent connection).
    enum AgentSessions {
        /// `AgentSessionOrdering.rawValue`; when never set or unrecognized, the default "freshness first" is used.
        static let ordering = "agentSessions.ordering"
    }
}
