import Foundation

// This file is the OTA control-plane wire DTO private to slashvibe-device-bridge.
// It does not depend on SlashVibeDomain.framework and does not compile Domain sources;
// compatibility with Domain is guaranteed by Tests/Device/FirmwareUpdate/ScreenFirmwareUpdateOTACommandTests.swift.

enum ScreenFirmwareUpdateControlCommand: String, Codable, Sendable, Equatable {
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

struct ScreenFirmwareUpdateControlRequest: Codable, Sendable, Equatable {
    static let currentVersion = 1

    let version: Int
    let id: UUID
    let command: ScreenFirmwareUpdateControlCommand
    let path: String?
    let assetsPath: String?
    let target: DeviceFirmwareTarget?
    let hallValue: Int?
    let hallCondition: WirelessHallCondition?
    let manifestPath: String?

    init(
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

struct ScreenFirmwareUpdateControlError: Codable, Sendable, Equatable {
    let code: String
    let message: String

    init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

struct ScreenFirmwareUpdateControlResponse: Codable, Sendable, Equatable {
    let version: Int
    let id: UUID?
    let ok: Bool
    let snapshot: ScreenFirmwareUpdateSnapshot?
    let image: ScreenFirmwareImageMetadata?
    let workflowSnapshot: DeviceFirmwareWorkflowSnapshot?
    let deviceSnapshot: DeviceFirmwareUpdateSnapshot?
    let resources: ScreenUIAssetMetadata?
    let activation: ScreenFirmwareActivationRecord?
    let confirmation: ScreenFirmwareActivationConfirmation?
    let diagnostics: [String]?
    let inspection: ScreenFirmwareDeviceInspection?
    let hallSnapshot: WirelessHallCalibrationSnapshot?
    let error: ScreenFirmwareUpdateControlError?

    init(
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

struct DeviceInstanceIdentity: RawRepresentable, Hashable, Sendable, Codable {
    let rawValue: String
}

enum DeviceEndpointStatus: String, Hashable, Sendable, Codable {
    case disconnected
    case connecting
    case ready
    case degraded
    case failed
}

struct ScreenFirmwareDeviceInspection: Codable, Sendable, Equatable {
    let observation: ScreenFirmwareDeviceObservation
    let deviceIdentity: DeviceInstanceIdentity?
    let endpointStatus: DeviceEndpointStatus?
}

struct EndpointBindingGeneration: RawRepresentable, Hashable, Comparable, Codable, Sendable {
    static let initial = EndpointBindingGeneration(rawValue: 0)

    let rawValue: UInt64

    init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    func advanced() -> Self {
        precondition(rawValue < UInt64.max, "Endpoint binding generation exhausted")
        return EndpointBindingGeneration(rawValue: rawValue + 1)
    }
}

struct ScreenFirmwareDeviceHealth: Codable, Sendable, Equatable {
    let state: String
    let pendingVerify: Bool

    init(state: String, pendingVerify: Bool) {
        self.state = state
        self.pendingVerify = pendingVerify
    }
}

struct ScreenFirmwareDeviceObservation: Codable, Sendable, Equatable {
    let bindingGeneration: EndpointBindingGeneration
    let applicationName: String?
    let version: String?
    let runningPartition: String
    let configuredPartition: String
    let health: ScreenFirmwareDeviceHealth?
    let elfSHA256: String?
    let uiAssets: ScreenUIAssetObservation?
    let uiOTASlots: [ScreenUIOTASlotObservation]?

    init(
        bindingGeneration: EndpointBindingGeneration,
        applicationName: String?,
        version: String?,
        runningPartition: String,
        configuredPartition: String,
        health: ScreenFirmwareDeviceHealth?,
        elfSHA256: String? = nil,
        uiAssets: ScreenUIAssetObservation? = nil,
        uiOTASlots: [ScreenUIOTASlotObservation]? = nil
    ) {
        self.bindingGeneration = bindingGeneration
        self.applicationName = applicationName
        self.version = version
        self.runningPartition = runningPartition
        self.configuredPartition = configuredPartition
        self.health = health
        self.elfSHA256 = elfSHA256
        self.uiAssets = uiAssets
        self.uiOTASlots = uiOTASlots
    }
}

struct ScreenFirmwareActivationRecord: Codable, Sendable, Equatable {
    let operationID: UUID
    let imageSHA256: String
    let imageProjectName: String
    let imageVersion: String
    let imageByteCount: Int
    let targetPartition: String
    let createdAt: Date
    var bundle: ScreenFirmwareBundleActivation?

    init(
        operationID: UUID,
        imageSHA256: String,
        imageProjectName: String,
        imageVersion: String,
        imageByteCount: Int,
        targetPartition: String,
        createdAt: Date,
        bundle: ScreenFirmwareBundleActivation? = nil
    ) {
        self.operationID = operationID
        self.imageSHA256 = imageSHA256
        self.imageProjectName = imageProjectName
        self.imageVersion = imageVersion
        self.imageByteCount = imageByteCount
        self.targetPartition = targetPartition
        self.createdAt = createdAt
        self.bundle = bundle
    }
}

struct ScreenFirmwareActivationConfirmation: Codable, Sendable, Equatable {
    let operationID: UUID
    let observation: ScreenFirmwareDeviceObservation

    init(operationID: UUID, observation: ScreenFirmwareDeviceObservation) {
        self.operationID = operationID
        self.observation = observation
    }
}

struct ScreenFirmwareImageMetadata: Codable, Sendable, Equatable {
    let url: URL
    let displayName: String
    let projectName: String
    let version: String
    let buildDate: String
    let byteCount: Int
    let sha256: String
    let elfSHA256: String?

    init(
        url: URL,
        displayName: String,
        projectName: String,
        version: String,
        buildDate: String,
        byteCount: Int,
        sha256: String,
        elfSHA256: String? = nil
    ) {
        self.url = url
        self.displayName = displayName
        self.projectName = projectName
        self.version = version
        self.buildDate = buildDate
        self.byteCount = byteCount
        self.sha256 = sha256
        self.elfSHA256 = elfSHA256
    }
}

enum ScreenFirmwareUpdatePhase: String, Codable, Sendable, Equatable {
    case idle
    case preparing
    case transferring
    case awaitingReconciliation
    case outcomeUnknown
    case failed
}

struct ScreenFirmwareTransferProgress: Codable, Sendable, Equatable {
    let completedByteCount: Int
    let totalByteCount: Int

    init(completedByteCount: Int, totalByteCount: Int) {
        self.completedByteCount = completedByteCount
        self.totalByteCount = totalByteCount
    }
}

struct ScreenFirmwareUpdateFailure: Codable, Sendable, Equatable {
    let description: String
    let requiresReconciliation: Bool
    /// Kept consistent with the same-named field in Domain: error case names and associated values, shared by the UI and the CLI.
    let diagnostic: String?

    init(description: String, requiresReconciliation: Bool, diagnostic: String? = nil) {
        self.description = description
        self.requiresReconciliation = requiresReconciliation
        self.diagnostic = diagnostic
    }
}

struct ScreenFirmwareUpdateSnapshot: Codable, Sendable, Equatable {
    let phase: ScreenFirmwareUpdatePhase
    let image: ScreenFirmwareImageMetadata?
    let progress: ScreenFirmwareTransferProgress?
    let targetPartition: String?
    let failure: ScreenFirmwareUpdateFailure?

    init(
        phase: ScreenFirmwareUpdatePhase,
        image: ScreenFirmwareImageMetadata?,
        progress: ScreenFirmwareTransferProgress?,
        targetPartition: String?,
        failure: ScreenFirmwareUpdateFailure?
    ) {
        self.phase = phase
        self.image = image
        self.progress = progress
        self.targetPartition = targetPartition
        self.failure = failure
    }

    static let idle = ScreenFirmwareUpdateSnapshot(
        phase: .idle,
        image: nil,
        progress: nil,
        targetPartition: nil,
        failure: nil
    )
}

struct ScreenUIAssetMetadata: Codable, Sendable, Equatable {
    let byteCount: Int
    let sha256: String
    let schema: Int
    let packVersion: String

    init(byteCount: Int, sha256: String, schema: Int, packVersion: String) {
        self.byteCount = byteCount
        self.sha256 = sha256
        self.schema = schema
        self.packVersion = packVersion
    }
}

struct ScreenUIAssetObservation: Codable, Sendable, Equatable {
    let partition: String
    let byteCount: Int
    let sha256: String?
    let schema: Int
    let packVersion: String?
    let ready: Bool
    let verified: Bool
    let bundleID: String?

    init(partition: String, byteCount: Int, sha256: String?, schema: Int,
                packVersion: String?, ready: Bool, verified: Bool, bundleID: String?) {
        self.partition = partition
        self.byteCount = byteCount
        self.sha256 = sha256
        self.schema = schema
        self.packVersion = packVersion
        self.ready = ready
        self.verified = verified
        self.bundleID = bundleID
    }
}

struct ScreenUIOTASlotObservation: Codable, Sendable, Equatable {
    let slot: String
    let phase: String
    let bundleID: String?
    let appSHA256: String?
    let assetSHA256: String?
    let assetByteCount: Int
    init(slot: String, phase: String, bundleID: String?, appSHA256: String?,
                assetSHA256: String?, assetByteCount: Int) {
        self.slot = slot
        self.phase = phase
        self.bundleID = bundleID
        self.appSHA256 = appSHA256
        self.assetSHA256 = assetSHA256
        self.assetByteCount = assetByteCount
    }
}

struct ScreenFirmwareBundleActivation: Codable, Sendable, Equatable {
    let bundleID: String
    let resources: ScreenUIAssetMetadata
    let targetAssetsPartition: String
    let originalRunningPartition: String
    let originalConfiguredPartition: String
    let originalELFSHA256: String
    let appELFSHA256: String
    let hardwareProfile: String?
    var activationEndAttempted: Bool

    init(bundleID: String, resources: ScreenUIAssetMetadata,
                targetAssetsPartition: String, originalRunningPartition: String,
                originalConfiguredPartition: String, originalELFSHA256: String,
                appELFSHA256: String, hardwareProfile: String? = nil, activationEndAttempted: Bool = false) {
        self.bundleID = bundleID
        self.resources = resources
        self.targetAssetsPartition = targetAssetsPartition
        self.originalRunningPartition = originalRunningPartition
        self.originalConfiguredPartition = originalConfiguredPartition
        self.originalELFSHA256 = originalELFSHA256
        self.appELFSHA256 = appELFSHA256
        self.hardwareProfile = hardwareProfile
        self.activationEndAttempted = activationEndAttempted
    }
}

struct WirelessHallObservation: Sendable, Equatable, Codable {
    enum State: UInt8, Sendable, Codable { case disabled, idle, capturing, saving, ready, failed }
    enum Result: UInt8, Sendable, Codable { case ok, notEnabled, invalid, busy, noSample, timeout, cancelled, storage }
    enum Position: UInt8, Sendable, Codable { case unknown, open, closed }
    let state: State
    let result: Result
    let calibrated: Bool
    let sampleValid: Bool
    let position: Position
    let remote: WirelessHallRemoteReading?
    var isActive: Bool { state == .capturing || state == .saving }

    init(state: State, result: Result, calibrated: Bool, sampleValid: Bool, position: Position, remote: WirelessHallRemoteReading? = nil) {
        self.state = state; self.result = result; self.calibrated = calibrated
        self.sampleValid = sampleValid; self.position = position; self.remote = remote
    }
}

enum WirelessHallCalibrationError: Error, Sendable, Equatable, Codable {
    case busy, unresolvedActivation, unsupported, invalidResponse, timeout, disconnected
    case deviceRejected(WirelessHallObservation.Result)
    case transport(String)
}

struct WirelessHallCalibrationSnapshot: Sendable, Equatable, Codable {
    enum Phase: String, Sendable, Codable { case idle, checking, preparing, running, cancelling, succeeded, settingsSaved, cancelled, failed, outcomeUnknown }
    var phase: Phase = .idle
    var observation: WirelessHallObservation?
    var capture: WirelessHallCapture?
    var failure: WirelessHallCalibrationError?
    var isWorking: Bool { [.checking, .preparing, .running, .cancelling].contains(phase) }
    init() {}
}

/// Integer mV only; 0xffff means invalid, never zero volts.
/// Kept in sync with WirelessHallRemoteReading in SlashVibeDomain (an independent copy of the wire contract).
struct WirelessHallRemoteReading: Sendable, Equatable, Codable {
    /// flags bit layout: bits 0-2 mirror state, 3 baseline valid, 4 mirrors sampleValid, 5-6 mirror position,
    /// 8 LED, 9 STREAM, 10 measurement valid; bit 7 and 11-15 are reserved, and any of them appearing in a response invalidates it entirely.
    enum Flags {
        static let stateMask: UInt16 = 0x7
        static let baselineValidMask: UInt16 = 0x8
        static let sampleValidMask: UInt16 = 0x10
        static let positionMask: UInt16 = 0x3 << 5
        static let ledMask: UInt16 = 0x100
        static let streamMask: UInt16 = 0x200
        static let measurementValidMask: UInt16 = 0x400
        static let definedMask: UInt16 =
            stateMask | baselineValidMask | sampleValidMask | positionMask | ledMask | streamMask | measurementValidMask
        static let reservedMask: UInt16 = ~definedMask
    }
    let flags: UInt16
    let normalizedMV: UInt16
    let baselineMV: UInt16
    let rangeMV: UInt16
    let physicalMV: UInt16
    let rawADC: UInt16
    let supplyMV: UInt16
    let sampleSequence: UInt8
    let deviceTimeMS: UInt32
    let receivedMS: UInt32
    let ageMS: UInt32
    var ledEnabled: Bool { flags & Flags.ledMask != 0 }
    var streamEnabled: Bool { flags & Flags.streamMask != 0 }
    var measurementValid: Bool {
        flags & Flags.measurementValidMask != 0
            && normalizedMV != 0xffff && physicalMV != 0xffff && rawADC != 0xffff && supplyMV != 0xffff
    }
    var deviationMV: Int? { flags & Flags.baselineValidMask != 0 && measurementValid ? abs(Int(normalizedMV) - Int(baselineMV)) : nil }
    var lowerMV: Int? { flags & Flags.baselineValidMask != 0 ? max(0, Int(baselineMV) - Int(rangeMV)) : nil }
    var upperMV: Int? { flags & Flags.baselineValidMask != 0 ? min(3300, Int(baselineMV) + Int(rangeMV)) : nil }
    init(flags: UInt16, normalizedMV: UInt16, baselineMV: UInt16, rangeMV: UInt16,
                physicalMV: UInt16, rawADC: UInt16, supplyMV: UInt16, sampleSequence: UInt8 = 0,
                deviceTimeMS: UInt32 = 0, receivedMS: UInt32 = 0, ageMS: UInt32 = 0) {
        self.flags = flags; self.normalizedMV = normalizedMV; self.baselineMV = baselineMV; self.rangeMV = rangeMV
        self.physicalMV = physicalMV; self.rawADC = rawADC; self.supplyMV = supplyMV
        self.sampleSequence = sampleSequence; self.deviceTimeMS = deviceTimeMS; self.receivedMS = receivedMS; self.ageMS = ageMS
    }
}
enum WirelessHallCondition: String, Sendable, Codable, CaseIterable {
    case transition, dockedClosed = "docked_closed", dockedOpen = "docked_open"
    case detachedClosed = "detached_closed", detachedOpen = "detached_open"
}
struct WirelessHallCaptureRecord: Sendable, Equatable, Codable {
    let hostReceivedAt: Date
    let condition: WirelessHallCondition
    let observation: WirelessHallObservation
    init(hostReceivedAt: Date, condition: WirelessHallCondition, observation: WirelessHallObservation) {
        self.hostReceivedAt = hostReceivedAt; self.condition = condition; self.observation = observation
    }
}
/// Kept in sync with WirelessHallCapture in SlashVibeDomain (an independent copy of the wire contract).
struct WirelessHallCapture: Sendable, Equatable, Codable {
    enum Limits {
        static let maxDurationSeconds = 120
        static let maxRecords = 2048
    }
    var active = false
    var condition: WirelessHallCondition = .transition
    var records: [WirelessHallCaptureRecord] = []
    var originalStreamEnabled: Bool?
    var restorationConfirmed = false
    var streamInterrupted = false
    var stale = true
    var startedAt = Date()
    init() {}
}
