import Foundation

/// op catalog (rawValue is the wire string). Authority on the op list:
/// docs/modules/EmbeddedSystemIntegration/runtime/device-runtime-ipc-v1.md "op catalog".
/// Includes the child process → host reverse request family (`cli.*`, same-shaped envelope, direction distinguished by the sending and receiving side).
public enum DeviceRuntimeIPCOp: String, Sendable, CaseIterable, Equatable {
    case runtimeStart = "runtime.start"
    case runtimeStop = "runtime.stop"
    case runtimeSendInputCommand = "runtime.sendInputCommand"
    case runtimeSendHostDisplayState = "runtime.sendHostDisplayState"
    case runtimeSendUserActionResult = "runtime.sendUserActionResult"
    case runtimeSendOtherDictationResult = "runtime.sendOtherDictationResult"
    case runtimeSendRecordingState = "runtime.sendRecordingState"

    case projectionCurrentProjectionContext = "projection.currentProjectionContext"
    case projectionPublishProjection = "projection.publishProjection"

    case settingsSendSettingsCommand = "settings.sendSettingsCommand"
    case settingsUploadSoundAsset = "settings.uploadSoundAsset"
    case settingsClearSoundAsset = "settings.clearSoundAsset"

    case debugQueryRunningFirmwareHealth = "debug.queryRunningFirmwareHealth"
    case debugQueryRunningFirmwareVersion = "debug.queryRunningFirmwareVersion"
    case debugSendInputCommand = "debug.sendInputCommand"
    case debugInspectScreenDebug = "debug.inspectScreenDebug"
    case debugReadTXBattery = "debug.readTXBattery"
    case debugRequestInputDiagnostics = "debug.requestInputDiagnostics"
    case debugRequestBoardLED = "debug.requestBoardLED"

    case maintenanceAcquireSession = "maintenance.acquireSession"
    case maintenanceInspectCurrentDevice = "maintenance.inspectCurrentDevice"
    case maintenanceRestartCurrentDevice = "maintenance.restartCurrentDevice"
    case maintenanceQueryRunningFirmwareVersion = "maintenance.queryRunningFirmwareVersion"
    case maintenanceQueryControllerUSB = "maintenance.queryControllerUSB"
    case maintenanceQueryMicStatus = "maintenance.queryMicStatus"

    case otaSessionSendRequest = "otaSession.sendRequest"
    case otaSessionSendDebugCommand = "otaSession.sendDebugCommand"
    case otaSessionRelease = "otaSession.release"

    case pluginDisplayStartSession = "pluginDisplay.startSession"
    case pluginDisplaySubmitFrame = "pluginDisplay.submitFrame"
    case pluginDisplayStopSession = "pluginDisplay.stopSession"

    case cliScreenOta = "cli.screenOta"
    case cliScreenDebug = "cli.screenDebug"
}

/// Catalog of events channel stream names.
public enum DeviceRuntimeIPCStream: String, Sendable, CaseIterable, Equatable {
    case connectionStates
    case capabilities
    case inboundEvents
    case settingsResponses
    case firmwareSessionEvents
    case projectionResults
    case inputDiagnostics
    case pluginInputEvents
    case displayChannelStates
}
