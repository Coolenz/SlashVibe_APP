import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor ScreenFirmwareActivationCoordinator {
    private let journal: any ScreenFirmwareActivationJournalStore
    private let endSender: any ScreenFirmwareActivationEndPort
    private let currentScreenEndpoint: @Sendable () async -> DeviceEndpointSnapshot?
    private let now: @Sendable () -> Date
    private let makeOperationID: @Sendable () -> UUID

    private var activationInProgress = false
    private var reconciliationInProgress = false

    public init(
        journal: any ScreenFirmwareActivationJournalStore,
        endSender: any ScreenFirmwareActivationEndPort,
        currentScreenEndpoint: @escaping @Sendable () async -> DeviceEndpointSnapshot? = { nil },
        now: @escaping @Sendable () -> Date = Date.init,
        makeOperationID: @escaping @Sendable () -> UUID = UUID.init
    ) {
        self.journal = journal
        self.endSender = endSender
        self.currentScreenEndpoint = currentScreenEndpoint
        self.now = now
        self.makeOperationID = makeOperationID
    }

    public func status() async -> ScreenFirmwareActivationStatus {
        do {
            if let record = try await journal.load() {
                return .outcomeUnknown(record)
            }
            return .clear
        } catch {
            return .journalUnreadable(error.localizedDescription)
        }
    }

    public func archiveFailedUpdate() async throws {
        guard !activationInProgress, !reconciliationInProgress else {
            throw ScreenFirmwareActivationError.activationAlreadyInProgress
        }
        reconciliationInProgress = true
        defer { reconciliationInProgress = false }
        try await journal.archiveFailedUpdate()
    }

    @discardableResult
    public func sendActivationEndOnce(
        image: ScreenFirmwareImageMetadata,
        targetPartition: String,
        reservedBundleRecord: ScreenFirmwareActivationRecord? = nil
    ) async throws -> ScreenFirmwareActivationRecord {
        guard !activationInProgress, !reconciliationInProgress else {
            throw ScreenFirmwareActivationError.activationAlreadyInProgress
        }
        activationInProgress = true
        defer { activationInProgress = false }

        var record = ScreenFirmwareActivationRecord(
            operationID: makeOperationID(),
            imageSHA256: image.sha256,
            imageProjectName: image.projectName,
            imageVersion: image.version,
            imageByteCount: image.byteCount,
            targetPartition: targetPartition,
            createdAt: now()
        )

        do {
            // This is a write-ahead barrier: once persisted, END must never be replayed.
            if let reservedBundleRecord {
                guard reservedBundleRecord.targetPartition == targetPartition,
                      reservedBundleRecord.imageSHA256 == image.sha256,
                      reservedBundleRecord.bundle != nil,
                      try await journal.load() == reservedBundleRecord else {
                    throw ScreenFirmwareActivationError.activationOutcomeUnknown("Bundle journal changed before END.")
                }
                record = try await journal.markBundleEndAttempted(operationID: reservedBundleRecord.operationID)
            } else {
                switch try await journal.reserve(record) {
                case .reserved: break
                case .existing(let existing):
                    throw ScreenFirmwareActivationError.pendingActivationRequiresReconciliation(existing.operationID)
                }
            }
        } catch let error as ScreenFirmwareActivationError {
            throw error
        } catch {
            throw ScreenFirmwareActivationError.activationJournalUnreadable(
                error.localizedDescription
            )
        }

        do {
            try await endSender.sendActivationEnd()
            return record
        } catch {
            throw ScreenFirmwareActivationError.activationOutcomeUnknown(
                "The Screen did not confirm the firmware commit (operation \(record.operationID.uuidString)); the result is checked automatically on the next connection."
            )
        }
    }

    public func reserveBundle(
        image: ScreenFirmwareImageMetadata,
        targetPartition: String,
        bundle: ScreenFirmwareBundleActivation
    ) async throws -> ScreenFirmwareActivationRecord {
        guard !activationInProgress, !reconciliationInProgress else {
            throw ScreenFirmwareActivationError.activationAlreadyInProgress
        }
        activationInProgress = true
        defer { activationInProgress = false }
        let record = ScreenFirmwareActivationRecord(operationID: makeOperationID(),
            imageSHA256: image.sha256, imageProjectName: image.projectName,
            imageVersion: image.version, imageByteCount: image.byteCount,
            targetPartition: targetPartition, createdAt: now(), bundle: bundle)
        do {
            switch try await journal.reserve(record) {
            case .reserved: return record
            case .existing(let existing):
                throw ScreenFirmwareActivationError.pendingActivationRequiresReconciliation(existing.operationID)
            }
        } catch let error as ScreenFirmwareActivationError {
            throw error
        } catch {
            throw ScreenFirmwareActivationError.activationJournalUnreadable(error.localizedDescription)
        }
    }

    public func reconcile(
        observation: ScreenFirmwareDeviceObservation
    ) async throws -> ScreenFirmwareActivationConfirmation {
        guard !activationInProgress, !reconciliationInProgress else {
            throw ScreenFirmwareActivationError.activationAlreadyInProgress
        }
        reconciliationInProgress = true
        defer { reconciliationInProgress = false }

        let record: ScreenFirmwareActivationRecord
        do {
            guard let loaded = try await journal.load() else {
                throw ScreenFirmwareActivationError.noPendingActivation
            }
            record = loaded
        } catch let error as ScreenFirmwareActivationError {
            throw error
        } catch {
            throw ScreenFirmwareActivationError.activationJournalUnreadable(
                error.localizedDescription
            )
        }

        let verdict = ScreenFirmwareActivationVerifier.verdict(
            record: record,
            observation: observation
        )
        try await validateCurrentBinding(for: observation)

        switch verdict {
        case .installed:
            try await resolveJournal(record: record)
            return ScreenFirmwareActivationConfirmation(
                operationID: record.operationID,
                observation: observation
            )
        case .awaitingRestart:
            throw ScreenFirmwareActivationError.activationAwaitingRestart(
                targetPartition: record.targetPartition
            )
        case .rolledBack(let targetPartition):
            try await resolveJournal(record: record)
            throw ScreenFirmwareActivationError.activationRolledBack(
                targetPartition: targetPartition
            )
        case .abortedBeforeActivation(let targetPartition):
            try await resolveJournal(record: record)
            throw ScreenFirmwareActivationError.activationAborted(
                targetPartition: targetPartition
            )
        case .notApplied(let targetPartition, let reasons):
            try await resolveJournal(record: record)
            throw ScreenFirmwareActivationError.activationNotApplied(
                targetPartition: targetPartition,
                reasons: reasons
            )
        case .inconclusive(let reasons):
            throw ScreenFirmwareActivationError.reconciliationInconclusive(reasons)
        }
    }

    private func resolveJournal(record: ScreenFirmwareActivationRecord) async throws {
        do {
            guard try await journal.resolve(operationID: record.operationID) else {
                throw ScreenFirmwareActivationError.activationOutcomeUnknown(
                    "Activation journal \(record.operationID.uuidString) was superseded before reconciliation completed."
                )
            }
        } catch let error as ScreenFirmwareActivationError {
            throw error
        } catch {
            throw ScreenFirmwareActivationError.activationOutcomeUnknown(
                "Device state was verified, but journal \(record.operationID.uuidString) could not be cleared."
            )
        }
    }

    private func validateCurrentBinding(
        for observation: ScreenFirmwareDeviceObservation
    ) async throws {
        let endpoint = await currentScreenEndpoint()
        let factoryRecoveryObservation =
            observation.applicationName == "slashvibe_recovery"
            && observation.runningPartition == "factory"
            && observation.configuredPartition == "factory"
            && observation.health?.state.lowercased() == "factory"
        let endpointStatusAccepted = endpoint?.status == .ready
            || (endpoint?.status == .degraded && factoryRecoveryObservation)
        guard endpoint?.descriptor.role == .screen,
              endpointStatusAccepted,
              endpoint?.bindingGeneration == observation.bindingGeneration else {
            throw ScreenFirmwareActivationError.deviceObservationNotCurrent(
                expected: endpoint?.bindingGeneration,
                received: observation.bindingGeneration
            )
        }
    }
}
