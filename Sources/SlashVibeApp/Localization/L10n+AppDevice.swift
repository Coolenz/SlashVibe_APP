import Foundation

/// Typed accessors for the `AppDevice` catalog. Key literals are for Xcode extraction;
/// coverage is guarded in both directions by `Scripts/checks/check_localization.sh`.
extension L10n {
    enum AppDevice {
        static var boardLEDTitle: String {
            String(localized: LocalizedStringResource("device.boardLED.title", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDHint: String {
            String(localized: LocalizedStringResource("device.boardLED.hint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDOn: String {
            String(localized: LocalizedStringResource("device.boardLED.on", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDOff: String {
            String(localized: LocalizedStringResource("device.boardLED.off", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDWorking: String {
            String(localized: LocalizedStringResource("device.boardLED.working", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDUnknown: String {
            String(localized: LocalizedStringResource("device.boardLED.unknown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDDisconnected: String {
            String(localized: LocalizedStringResource("device.boardLED.disconnected", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDBusy: String {
            String(localized: LocalizedStringResource("device.boardLED.busy", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDUnsupported: String {
            String(localized: LocalizedStringResource("device.boardLED.unsupported", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var boardLEDFailed: String {
            String(localized: LocalizedStringResource("device.boardLED.failed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerTitle: String {
            String(localized: LocalizedStringResource("device.txPower.title", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerUnknown: String {
            String(localized: LocalizedStringResource("device.txPower.unknown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerInvalid: String {
            String(localized: LocalizedStringResource("device.txPower.invalid", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerStale: String {
            String(localized: LocalizedStringResource("device.txPower.stale", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerDisconnected: String {
            String(localized: LocalizedStringResource("device.txPower.disconnected", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerPaused: String {
            String(localized: LocalizedStringResource("device.txPower.paused", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerUnavailable: String {
            String(localized: LocalizedStringResource("device.txPower.unavailable", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerQueryFailed: String {
            String(localized: LocalizedStringResource("device.txPower.queryFailed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerCharging: String {
            String(localized: LocalizedStringResource("device.txPower.charging", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var txPowerExternal: String {
            String(localized: LocalizedStringResource("device.txPower.external", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallInterrupted: String {
            String(localized: LocalizedStringResource("device.hall.interrupted", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallSettingsSaved: String {
            String(localized: LocalizedStringResource("device.hall.settingsSaved", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallControls: String {
            String(localized: LocalizedStringResource("device.hall.controls", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallRange: String {
            String(localized: LocalizedStringResource("device.hall.range", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallSetRange: String {
            String(localized: LocalizedStringResource("device.hall.setRange", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallLed: String {
            String(localized: LocalizedStringResource("device.hall.led", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallStream: String {
            String(localized: LocalizedStringResource("device.hall.stream", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallCapture: String {
            String(localized: LocalizedStringResource("device.hall.capture", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallCaptureStop: String {
            String(localized: LocalizedStringResource("device.hall.captureStop", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallExport: String {
            String(localized: LocalizedStringResource("device.hall.export", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallCondition: String {
            String(localized: LocalizedStringResource("device.hall.condition", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallStale: String {
            String(localized: LocalizedStringResource("device.hall.stale", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallLive: String {
            String(localized: LocalizedStringResource("device.hall.live", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallRestored: String {
            String(localized: LocalizedStringResource("device.hall.restored", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallRestorePending: String {
            String(localized: LocalizedStringResource("device.hall.restorePending", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallRemoteHint: String {
            String(localized: LocalizedStringResource("device.hall.remoteHint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallTitle: String {
            String(localized: LocalizedStringResource("device.hall.title", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallHint: String {
            String(localized: LocalizedStringResource("device.hall.hint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallQuery: String {
            String(localized: LocalizedStringResource("device.hall.query", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallStart: String {
            String(localized: LocalizedStringResource("device.hall.start", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallCancel: String {
            String(localized: LocalizedStringResource("device.hall.cancel", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallUnchecked: String {
            String(localized: LocalizedStringResource("device.hall.unchecked", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallChecking: String {
            String(localized: LocalizedStringResource("device.hall.checking", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallRunning: String {
            String(localized: LocalizedStringResource("device.hall.running", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallCancelling: String {
            String(localized: LocalizedStringResource("device.hall.cancelling", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallSucceeded: String {
            String(localized: LocalizedStringResource("device.hall.succeeded", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallCancelled: String {
            String(localized: LocalizedStringResource("device.hall.cancelled", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallUnknown: String {
            String(localized: LocalizedStringResource("device.hall.unknown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallQueryDone: String {
            String(localized: LocalizedStringResource("device.hall.queryDone", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallActive: String {
            String(localized: LocalizedStringResource("device.hall.active", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallUnsupported: String {
            String(localized: LocalizedStringResource("device.hall.unsupported", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallTimeout: String {
            String(localized: LocalizedStringResource("device.hall.timeout", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallCancelBusy: String {
            String(localized: LocalizedStringResource("device.hall.cancelBusy", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallNoSample: String {
            String(localized: LocalizedStringResource("device.hall.noSample", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var hallStorage: String {
            String(localized: LocalizedStringResource("device.hall.storage", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }


        static var initializationHallRange: String {
            String(localized: LocalizedStringResource("device.initialization.hallRange", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationHallRangeHint: String {
            String(localized: LocalizedStringResource("device.initialization.hallRangeHint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationInvalidHallRange: String {
            String(localized: LocalizedStringResource("device.initialization.invalidHallRange", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationUnsupportedHallRange: String {
            String(localized: LocalizedStringResource("device.initialization.unsupportedHallRange", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func initializationRequestedHallRange(_ millivolts: Int) -> String {
            String(
                format: String(localized: LocalizedStringResource("device.initialization.requestedHallRange", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main)),
                locale: AppLocale.resolutionLocale,
                arguments: [millivolts]
            )
        }

        static func initializationControllerRevision(_ version: String) -> String {
            String(
                format: String(localized: LocalizedStringResource("device.initialization.controllerRevision", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main)),
                locale: AppLocale.resolutionLocale,
                arguments: [version]
            )
        }

        static var initializationResponseTimeout: String {
            String(localized: LocalizedStringResource("device.initialization.responseTimeout", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationTitle: String {
            String(localized: LocalizedStringResource("device.initialization.title", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationCombined: String {
            String(localized: LocalizedStringResource("device.initialization.combined", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationCalibrationHint: String {
            String(localized: LocalizedStringResource("device.initialization.calibrationHint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationCheck: String {
            String(localized: LocalizedStringResource("device.initialization.check", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationStart: String {
            String(localized: LocalizedStringResource("device.initialization.start", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationUnchecked: String {
            String(localized: LocalizedStringResource("device.initialization.unchecked", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationReady: String {
            String(localized: LocalizedStringResource("device.initialization.ready", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationPreparing: String {
            String(localized: LocalizedStringResource("device.initialization.preparing", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationRunning: String {
            String(localized: LocalizedStringResource("device.initialization.running", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationSucceeded: String {
            String(localized: LocalizedStringResource("device.initialization.succeeded", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationFailed: String {
            String(localized: LocalizedStringResource("device.initialization.failed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationUnknown: String {
            String(localized: LocalizedStringResource("device.initialization.unknown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationTimeout: String {
            String(localized: LocalizedStringResource("device.initialization.timeout", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationBusy: String {
            String(localized: LocalizedStringResource("device.initialization.busy", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationDisconnected: String {
            String(localized: LocalizedStringResource("device.initialization.disconnected", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationActivationBlocked: String {
            String(localized: LocalizedStringResource("device.initialization.activationBlocked", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationUnsupportedDevice: String {
            String(localized: LocalizedStringResource("device.initialization.unsupportedDevice", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationUnsupportedFirmware: String {
            String(localized: LocalizedStringResource("device.initialization.unsupportedFirmware", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationInvalidResponse: String {
            String(localized: LocalizedStringResource("device.initialization.invalidResponse", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationCancelled: String {
            String(localized: LocalizedStringResource("device.initialization.cancelled", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationRejected: String {
            String(localized: LocalizedStringResource("device.initialization.rejected", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationDeviceFailed: String {
            String(localized: LocalizedStringResource("device.initialization.deviceFailed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var initializationTransportFailed: String {
            String(localized: LocalizedStringResource("device.initialization.transportFailed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioCurrentRoute: String {
            String(localized: LocalizedStringResource("device.audio.currentRoute", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioFailed: String {
            String(localized: LocalizedStringResource("device.audio.failed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioFallback: String {
            String(localized: LocalizedStringResource("device.audio.fallback", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioIdle: String {
            String(localized: LocalizedStringResource("device.audio.idle", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioMacDevice: String {
            String(localized: LocalizedStringResource("device.audio.macDevice", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioMacDeviceHint: String {
            String(localized: LocalizedStringResource("device.audio.macDeviceHint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioRefresh: String {
            String(localized: LocalizedStringResource("device.audio.refresh", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioRouteSystem: String {
            String(localized: LocalizedStringResource("device.audio.route.system", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioRouteUAC: String {
            String(localized: LocalizedStringResource("device.audio.route.uac", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioSlashVibeUAC: String {
            String(localized: LocalizedStringResource("device.audio.slashVibeUAC", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioSource: String {
            String(localized: LocalizedStringResource("device.audio.source", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioStarting: String {
            String(localized: LocalizedStringResource("device.audio.starting", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioSystemDefault: String {
            String(localized: LocalizedStringResource("device.audio.systemDefault", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioTitle: String {
            String(localized: LocalizedStringResource("device.audio.title", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioUACStatus: String {
            String(localized: LocalizedStringResource("device.audio.uacStatus", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceAudioUnavailable: String {
            String(localized: LocalizedStringResource("device.audio.unavailable", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceBrightness: String {
            String(localized: LocalizedStringResource("device.brightness", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareCancel: String {
            String(localized: LocalizedStringResource("device.firmware.cancel", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareResetFailed: String {
            String(localized: LocalizedStringResource("device.firmware.resetFailed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareResetFailedHint: String {
            String(localized: LocalizedStringResource("device.firmware.resetFailedHint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareInstall: String {
            String(localized: LocalizedStringResource("device.firmware.install", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareSection: String {
            String(localized: LocalizedStringResource("device.firmware.section", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareStatusAwaitingReconciliation: String {
            String(localized: LocalizedStringResource("device.firmware.status.awaitingReconciliation", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareStatusFailed: String {
            String(localized: LocalizedStringResource("device.firmware.status.failed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareStatusIdle: String {
            String(localized: LocalizedStringResource("device.firmware.status.idle", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareStatusOutcomeUnknown: String {
            String(localized: LocalizedStringResource("device.firmware.status.outcomeUnknown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareStatusPreparing: String {
            String(localized: LocalizedStringResource("device.firmware.status.preparing", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareStatusTransferring: String {
            String(localized: LocalizedStringResource("device.firmware.status.transferring", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceScreenTitle: String {
            String(localized: LocalizedStringResource("device.screen.title", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsJoystickOrientation: String {
            String(localized: LocalizedStringResource("device.settings.joystickOrientation", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsOrientationMirrorHorizontal: String {
            String(localized: LocalizedStringResource("device.settings.orientation.mirrorHorizontal", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsOrientationMirrorHorizontalRotateLeft90: String {
            String(localized: LocalizedStringResource("device.settings.orientation.mirrorHorizontalRotateLeft90", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsOrientationMirrorHorizontalRotateRight90: String {
            String(localized: LocalizedStringResource("device.settings.orientation.mirrorHorizontalRotateRight90", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsOrientationMirrorHorizontalUpsideDown: String {
            String(localized: LocalizedStringResource("device.settings.orientation.mirrorHorizontalUpsideDown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsOrientationNormal: String {
            String(localized: LocalizedStringResource("device.settings.orientation.normal", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsOrientationRotateLeft90: String {
            String(localized: LocalizedStringResource("device.settings.orientation.rotateLeft90", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsOrientationRotateRight90: String {
            String(localized: LocalizedStringResource("device.settings.orientation.rotateRight90", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsOrientationUpsideDown: String {
            String(localized: LocalizedStringResource("device.settings.orientation.upsideDown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsPresetMac: String {
            String(localized: LocalizedStringResource("device.settings.preset.mac", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsPresetPS5: String {
            String(localized: LocalizedStringResource("device.settings.preset.ps5", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsReload: String {
            String(localized: LocalizedStringResource("device.settings.reload", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSave: String {
            String(localized: LocalizedStringResource("device.settings.save", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSaving: String {
            String(localized: LocalizedStringResource("device.settings.saving", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSection: String {
            String(localized: LocalizedStringResource("device.settings.section", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundEffects: String {
            String(localized: LocalizedStringResource("device.settings.soundEffects", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsAttention: String {
            String(localized: LocalizedStringResource("device.settings.sounds.attention", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsDefault: String {
            String(localized: LocalizedStringResource("device.settings.sounds.default", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsError: String {
            String(localized: LocalizedStringResource("device.settings.sounds.error", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsFailed: String {
            String(localized: LocalizedStringResource("device.settings.sounds.failed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsReady: String {
            String(localized: LocalizedStringResource("device.settings.sounds.ready", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsSection: String {
            String(localized: LocalizedStringResource("device.settings.sounds.section", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsStartup: String {
            String(localized: LocalizedStringResource("device.settings.sounds.startup", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsUpload: String {
            String(localized: LocalizedStringResource("device.settings.sounds.upload", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsSoundsUploading: String {
            String(localized: LocalizedStringResource("device.settings.sounds.uploading", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStartupPreset: String {
            String(localized: LocalizedStringResource("device.settings.startupPreset", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStartupSound: String {
            String(localized: LocalizedStringResource("device.settings.startupSound", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusApplyFailed: String {
            String(localized: LocalizedStringResource("device.settings.status.applyFailed", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusBusy: String {
            String(localized: LocalizedStringResource("device.settings.status.busy", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusBusyOutcomeUnknown: String {
            String(localized: LocalizedStringResource("device.settings.status.busyOutcomeUnknown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusError: String {
            String(localized: LocalizedStringResource("device.settings.status.error", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusOutcomeUnknown: String {
            String(localized: LocalizedStringResource("device.settings.status.outcomeUnknown", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusReconnecting: String {
            String(localized: LocalizedStringResource("device.settings.status.reconnecting", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusRevision: String {
            String(localized: LocalizedStringResource("device.settings.status.revision", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusRevisionConflict: String {
            String(localized: LocalizedStringResource("device.settings.status.revisionConflict", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusSaving: String {
            String(localized: LocalizedStringResource("device.settings.status.saving", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSettingsStatusUnsupported: String {
            String(localized: LocalizedStringResource("device.settings.status.unsupported", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSpeakerTitle: String {
            String(localized: LocalizedStringResource("device.speaker.title", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSpeakerVolume: String {
            String(localized: LocalizedStringResource("device.speaker.volume", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSpeakerVolumeHint: String {
            String(localized: LocalizedStringResource("device.speaker.volumeHint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceSubtitle: String {
            String(localized: LocalizedStringResource("device.subtitle", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceTitle: String {
            String(localized: LocalizedStringResource("device.title", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareEmptyPackage: String {
            String(localized: LocalizedStringResource("device.firmware.emptyPackage", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareConnectionHint: String {
            String(localized: LocalizedStringResource("device.firmware.connectionHint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareWaitingController: String {
            String(localized: LocalizedStringResource("device.firmware.waitingController", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareWorkflowSucceeded: String {
            String(localized: LocalizedStringResource("device.firmware.workflowSucceeded", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static var deviceFirmwareWorkflowPartiallySucceeded: String {
            String(localized: LocalizedStringResource("device.firmware.workflowPartiallySucceeded", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main))
        }

        static func deviceFirmwareSkippedTargetsHint(_ targets: String) -> String {
            String(
                format: String(localized: LocalizedStringResource("device.firmware.skippedTargetsHint", table: "AppDevice", locale: AppLocale.resolutionLocale, bundle: .main)),
                locale: AppLocale.resolutionLocale,
                arguments: [targets]
            )
        }

    }
}
