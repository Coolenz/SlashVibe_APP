import Foundation
import SlashVibeDomain

public enum ScreenFirmwareUpdateControlCommand: String, Codable, Sendable, Equatable {
    case hallQuery = "hall-query"
    case hallStart = "hall-start"
    case hallCancel = "hall-cancel"
    case hallStatus = "hall-status"
    case hallRange = "hall-range"
    case hallStream = "hall-stream"
    case hallLED = "hall-led"
    case hallCapture = "hall-capture"
    case hallCaptureStop = "hall-capture-stop"
    case hallLabel = "hall-label"
    case update
    case workflowStatus = "workflow-status"
    case cancelWaiting = "cancel-waiting"
    case workflowReconcile = "workflow-reconcile"
    case resetFailed = "reset-failed"
    case status
    case inspect
    case txusb
    case restart
    case preflight
    case install
    case reconcile
}

public struct ScreenFirmwareUpdateControlRequest: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public let version: Int
    public let id: UUID
    public let command: ScreenFirmwareUpdateControlCommand
    public let path: String?
    public let assetsPath: String?
    public let target: DeviceFirmwareTarget?
    public let hallValue: Int?
    public let hallCondition: WirelessHallCondition?
    public let manifestPath: String?

    public init(
        version: Int = Self.currentVersion,
        id: UUID,
        command: ScreenFirmwareUpdateControlCommand,
        path: String? = nil,
        assetsPath: String? = nil,
        target: DeviceFirmwareTarget? = nil,
        manifestPath: String? = nil,
        hallValue: Int? = nil,
        hallCondition: WirelessHallCondition? = nil
    ) {
        self.version = version
        self.id = id
        self.command = command
        self.path = path
        self.assetsPath = assetsPath
        self.target = target
        self.manifestPath = manifestPath
        self.hallValue = hallValue
        self.hallCondition = hallCondition
    }
}

public struct ScreenFirmwareUpdateControlError: Codable, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct ScreenFirmwareUpdateControlResponse: Codable, Sendable, Equatable {
    public let version: Int
    public let id: UUID?
    public let ok: Bool
    public let snapshot: ScreenFirmwareUpdateSnapshot?
    public let image: ScreenFirmwareImageMetadata?
    public let workflowSnapshot: DeviceFirmwareWorkflowSnapshot?
    public let deviceSnapshot: DeviceFirmwareUpdateSnapshot?
    public let resources: ScreenUIAssetMetadata?
    public let activation: ScreenFirmwareActivationRecord?
    public let confirmation: ScreenFirmwareActivationConfirmation?
    public let diagnostics: [String]?
    public let inspection: ScreenFirmwareDeviceInspection?
    public let hallSnapshot: WirelessHallCalibrationSnapshot?
    public let error: ScreenFirmwareUpdateControlError?

    public init(
        version: Int = ScreenFirmwareUpdateControlRequest.currentVersion,
        id: UUID?,
        ok: Bool,
        snapshot: ScreenFirmwareUpdateSnapshot?,
        image: ScreenFirmwareImageMetadata? = nil,
        activation: ScreenFirmwareActivationRecord? = nil,
        confirmation: ScreenFirmwareActivationConfirmation? = nil,
        inspection: ScreenFirmwareDeviceInspection? = nil,
        diagnostics: [String]? = nil,
        error: ScreenFirmwareUpdateControlError? = nil,
        resources: ScreenUIAssetMetadata? = nil,
        deviceSnapshot: DeviceFirmwareUpdateSnapshot? = nil,
        workflowSnapshot: DeviceFirmwareWorkflowSnapshot? = nil,
        hallSnapshot: WirelessHallCalibrationSnapshot? = nil
    ) {
        self.hallSnapshot = hallSnapshot
        self.version = version
        self.id = id
        self.ok = ok
        self.snapshot = snapshot
        self.image = image
        self.activation = activation
        self.confirmation = confirmation
        self.diagnostics = diagnostics
        self.inspection = inspection
        self.error = error
        self.workflowSnapshot = workflowSnapshot
        self.deviceSnapshot = deviceSnapshot
        self.resources = resources
    }
}
