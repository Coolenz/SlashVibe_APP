import Foundation

public struct ScreenFirmwareDeviceHealth: Codable, Sendable, Equatable {
    public let state: String
    public let pendingVerify: Bool
    /// `nil` means the firmware did not expose an OTA activity field.
    public let otaActive: Bool?
    /// Whether the firmware recovered from an invalid OTA partition during this boot.
    public let recovered: Bool
    /// The OTA partition most recently judged invalid by the bootloader; `nil` means the firmware did not report.
    public let lastInvalidPartition: String?

    public init(
        state: String,
        pendingVerify: Bool,
        otaActive: Bool? = nil,
        recovered: Bool = false,
        lastInvalidPartition: String? = nil
    ) {
        self.state = state
        self.pendingVerify = pendingVerify
        self.otaActive = otaActive
        self.recovered = recovered
        self.lastInvalidPartition = lastInvalidPartition
    }
}

public struct ScreenFirmwareDeviceObservation: Codable, Sendable, Equatable {
    public let bindingGeneration: EndpointBindingGeneration
    public let applicationName: String?
    /// `nil` = the check did not get a version; both reconciliation and the pre-install comparison treat it as "unknown".
    public let version: String?
    public let runningPartition: String
    public let configuredPartition: String
    public let health: ScreenFirmwareDeviceHealth?
    public let elfSHA256: String?
    public let uiAssets: ScreenUIAssetObservation?
    public let uiOTASlots: [ScreenUIOTASlotObservation]?

    public var isLegacyFactory: Bool {
        applicationName == "slashvibe_recovery" || runningPartition == "factory"
            || configuredPartition == "factory"
    }

    public init(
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

public struct ScreenFirmwareActivationRecord: Codable, Sendable, Equatable {
    public let operationID: UUID
    public let imageSHA256: String
    public let imageProjectName: String
    public let imageVersion: String
    public let imageByteCount: Int
    public let imageELFSHA256: String?
    public let targetPartition: String
    public let createdAt: Date
    public var bundle: ScreenFirmwareBundleActivation?

    public init(
        operationID: UUID,
        imageSHA256: String,
        imageProjectName: String,
        imageVersion: String,
        imageByteCount: Int,
        targetPartition: String,
        createdAt: Date,
        bundle: ScreenFirmwareBundleActivation? = nil,
        imageELFSHA256: String? = nil
    ) {
        self.operationID = operationID
        self.imageSHA256 = imageSHA256
        self.imageProjectName = imageProjectName
        self.imageVersion = imageVersion
        self.imageByteCount = imageByteCount
        self.imageELFSHA256 = imageELFSHA256
        self.targetPartition = targetPartition
        self.createdAt = createdAt
        self.bundle = bundle
    }
}

public enum ScreenFirmwareActivationStatus: Sendable, Equatable {
    case clear
    case outcomeUnknown(ScreenFirmwareActivationRecord)
    case journalUnreadable(String)

    public var blocksInstallation: Bool {
        switch self {
        case .clear:
            false
        case .outcomeUnknown, .journalUnreadable:
            true
        }
    }

    public var blocksImageSelection: Bool {
        blocksInstallation
    }
}

public struct ScreenFirmwareActivationConfirmation: Codable, Sendable, Equatable {
    public let operationID: UUID
    public let observation: ScreenFirmwareDeviceObservation

    public init(operationID: UUID, observation: ScreenFirmwareDeviceObservation) {
        self.operationID = operationID
        self.observation = observation
    }
}

public protocol ScreenFirmwareActivationJournalStore: Sendable {
    func load() async throws -> ScreenFirmwareActivationRecord?
    func reserve(
        _ record: ScreenFirmwareActivationRecord
    ) async throws -> ScreenFirmwareActivationReservation
    func resolve(operationID: UUID) async throws -> Bool
    func archiveFailedUpdate() async throws
}

public extension ScreenFirmwareActivationJournalStore {
    func archiveFailedUpdate() async throws {
        throw ScreenFirmwareActivationError.activationJournalUnreadable("The activation journal does not support archiving.")
    }
}

public enum ScreenFirmwareActivationReservation: Sendable, Equatable {
    case reserved
    case existing(ScreenFirmwareActivationRecord)
}

public protocol ScreenFirmwareActivationEndPort: Sendable {
    func sendActivationEnd() async throws
}

public enum ScreenFirmwareActivationError: Error, Sendable, Equatable, LocalizedError {
    case activationAlreadyInProgress
    case pendingActivationRequiresReconciliation(UUID)
    case activationJournalUnreadable(String)
    case activationOutcomeUnknown(String)
    case noPendingActivation
    case deviceObservationNotCurrent(
        expected: EndpointBindingGeneration?,
        received: EndpointBindingGeneration
    )
    case reconciliationInconclusive([String])
    case activationRolledBack(targetPartition: String)
    case activationAborted(targetPartition: String)
    /// END has been committed and boot already points at the target slot; it takes effect only after reboot.
    case activationAwaitingRestart(targetPartition: String)
    /// The device is still running the original image; this install did not take effect; it can be reinstalled directly.
    case activationNotApplied(targetPartition: String, reasons: [String])

    public var errorDescription: String? {
        switch self {
        case .activationAlreadyInProgress:
            return "A Screen firmware activation is already in progress."
        case .pendingActivationRequiresReconciliation(let operationID):
            return "Screen firmware activation \(operationID.uuidString) is not confirmed yet; it is checked automatically on the next connection."
        case .activationJournalUnreadable(let detail):
            return "The Screen firmware activation journal is unreadable: \(detail)"
        case .activationOutcomeUnknown(let detail):
            return "The Screen firmware activation outcome is unknown: \(detail)"
        case .noPendingActivation:
            return "There is no pending Screen firmware activation to reconcile."
        case .deviceObservationNotCurrent(let expected, let received):
            let expectedValue = expected.map { String($0.rawValue) } ?? "none"
            return "Screen firmware device evidence is stale: current binding generation is \(expectedValue), received \(received.rawValue)."
        case .reconciliationInconclusive(let reasons):
            return "Screen firmware activation remains unresolved: \(reasons.joined(separator: "; "))"
        case .activationRolledBack(let targetPartition):
            return "Screen firmware activation rolled back from invalid partition \(targetPartition)."
        case .activationAborted(let targetPartition):
            return "Screen firmware bundle for \(targetPartition) was explicitly aborted before activation. A new installation can be started."
        case .activationAwaitingRestart(let targetPartition):
            return "Screen firmware is written to \(targetPartition) and takes effect after a restart."
        case .activationNotApplied(let targetPartition, let reasons):
            return "Screen firmware \(targetPartition) did not take effect: \(reasons.joined(separator: "; "))."
        }
    }

    /// Reconciliation is still in progress (waiting for the device to reboot or self-attest): the conclusion is undecided, the journal must be kept,
    /// and the caller must not publish a terminal failure on that basis.
    public var outcomeStillPending: Bool {
        switch self {
        case .activationAwaitingRestart, .reconciliationInconclusive: true
        default: false
        }
    }
}
