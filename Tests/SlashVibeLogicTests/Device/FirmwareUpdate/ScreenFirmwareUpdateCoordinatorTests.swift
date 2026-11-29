import CryptoKit
import Foundation
@testable import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct ScreenFirmwareUpdateCoordinatorTests {
    @Test(arguments: ["timeout", "bindingChanged", "writeFailure", "notReady", "cancelled"])
    func restartFailureAfterEndNeverRepeatsActivation(failure: String) async throws {
        let error: any Error
        switch failure {
        case "timeout": error = ScreenFirmwareDeviceRestartError.responseTimeout
        case "bindingChanged": error = ScreenFirmwareDeviceRestartError.bindingChanged
        case "writeFailure": error = ScreenFirmwareDeviceRestartError.writeFailed("USB removed")
        case "notReady": error = ScreenFirmwareDeviceRestartError.deviceNotReady
        default: error = CancellationError()
        }
        let transfer = FirmwareTransferDouble()
        let journal = UpdateJournalDouble()
        let restarter = FirmwareDeviceRestarterDouble(failure: error)
        let coordinator = ScreenFirmwareUpdateCoordinator(transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(), activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() },
            restartDevice: { try await restarter.restartCurrentDevice() },
            activationReconciliationAttempts: 3, sleep: { _ in })
        await #expect(throws: (any Error).self) { try await coordinator.installAndActivate(image: updateArtifact(byteCount: 32)) }
        #expect(await restarter.restartCount() == (failure == "notReady" ? 3 : 1))
        #expect(await transfer.endCount() == 1)
        #expect(await transfer.releaseCount() == 1)
        #expect(await journal.current() != nil)
        #expect(await coordinator.snapshot().phase == .outcomeUnknown)
        let recovered = ScreenFirmwareUpdateCoordinator(transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(observation: updateDeviceObservation()),
            activationJournal: journal, currentScreenEndpoint: { updateReadyScreenEndpoint() })
        _ = try await recovered.reconcileCurrentDevice()
        #expect(await journal.current() == nil)
        #expect(await transfer.endCount() == 1)
    }

    @Test(arguments: ["wrongVersion", "wrongPartition", "pendingVerify", "missingHealth", "disconnected"])
    func bootEvidenceMustConvergeBeforeReportingSuccess(defect: String) async throws {
        let bad = ScreenFirmwareDeviceObservation(bindingGeneration: .init(rawValue: 4),
            applicationName: "slashvibe_screen", version: defect == "wrongVersion" ? "2.4.0" : "2.4.1",
            runningPartition: defect == "wrongPartition" ? "ota_0" : "ota_1", configuredPartition: "ota_1",
            health: defect == "missingHealth" ? nil : .init(state: defect == "pendingVerify" ? "pending_verify" : "valid", pendingVerify: defect == "pendingVerify"))
        let observed: ScreenFirmwareDeviceObservation? = defect == "disconnected" ? nil : bad
        let inspector = AutomaticActivationInspectorDouble(observations: [updateDeviceObservation(version: "2.4.0"), observed, observed, observed])
        let transfer = FirmwareTransferDouble()
        let journal = UpdateJournalDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(transfer: transfer, deviceInspector: inspector,
            activationJournal: journal, currentScreenEndpoint: { updateReadyScreenEndpoint() },
            restartDevice: {}, activationReconciliationAttempts: 3, sleep: { _ in })
        await #expect(throws: (any Error).self) { try await coordinator.installAndActivate(image: updateArtifact(byteCount: 32)) }
        // Defects the device evidence can conclude on (version mismatch, missing health info) are cleared as "not in effect";
        // defects that need a restart or are still self-proving keep the pending intent.
        let unresolved = ["wrongPartition", "pendingVerify", "disconnected"].contains(defect)
        #expect(await coordinator.snapshot().phase == (unresolved ? .outcomeUnknown : .failed))
        #expect((await journal.current() != nil) == unresolved)
        #expect(await transfer.endCount() == 1)
        #expect(await transfer.releaseCount() == 1)
        if unresolved {
            await #expect(throws: ScreenFirmwareUpdateError.self) { try await coordinator.install(image: updateArtifact(byteCount: 32)) }
            #expect(await transfer.prepareCount() == 1)
        }
    }

    /// Single-target direct install: when the reported version is parseable, the same or newer version is rejected before transfer (anti-reflash; resource binding requires a version increase).
    @Test(arguments: ["2.4.1", "2.4.2", "3.0.0"])
    func nonNewerVersionIsRejectedBeforeTransfer(running: String) async throws {
        let transfer = FirmwareTransferDouble()
        let journal = UpdateJournalDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(observation: updateDeviceObservation(version: running)),
            activationJournal: journal)
        await #expect(throws: ScreenFirmwareUpdateError.self) {
            _ = try await coordinator.install(image: updateArtifact(byteCount: 32))
        }
        #expect(await transfer.prepareCount() == 0)
        #expect(await transfer.endCount() == 0)
        #expect(await journal.current() == nil)
    }

    /// A reported version that cannot be parsed (old firmware does not report a version) is not subject to the anti-reflash gate: enters transfer as usual,
    /// and whether a debt is owed is decided by the planning layer from local records.
    @Test
    func unreadableVersionProceedsToTransfer() async throws {
        let transfer = FirmwareTransferDouble()
        let journal = UpdateJournalDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(observation: updateDeviceObservation(version: "unknown")),
            activationJournal: journal)
        _ = try await coordinator.install(image: updateArtifact(byteCount: 32))
        #expect(await transfer.prepareCount() == 1)
        #expect(await journal.current() != nil)
    }

    @Test
    func installPublishesTransferProgressAndAwaitsReconciliation() async throws {
        let journal = UpdateJournalDouble()
        let transfer = FirmwareTransferDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(),
            activationJournal: journal
        )
        let artifact = updateArtifact(byteCount: 100)

        let record = try await coordinator.install(image: artifact)

        #expect(record.imageSHA256 == artifact.metadata.sha256)
        #expect(record.targetPartition == "ota_1")
        #expect(await transfer.receivedContents() == artifact.contents)
        #expect(await transfer.endCount() == 1)
        #expect(await transfer.releaseCount() == 1)
        #expect(await journal.current() == record)
        // The transient between install ending and reconcile only pins the phase and the pending mirror; progress echo and
        // partition are mirrors of the transfer double's bookkeeping and are not part of the snapshot contract.
        let transient = await coordinator.snapshot()
        #expect(transient.phase == .awaitingReconciliation)
        #expect(transient.image == artifact.metadata)
        #expect(transient.failure == nil)
    }

    @Test
    func pendingActivationBlocksBeforeTransferPreparation() async throws {
        let pending = updateActivationRecord()
        let journal = UpdateJournalDouble(record: pending)
        let transfer = FirmwareTransferDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(),
            activationJournal: journal
        )

        await #expect(throws: ScreenFirmwareUpdateError.activationBlocked(.outcomeUnknown(pending))) {
            try await coordinator.install(image: updateArtifact(byteCount: 32))
        }
        #expect(await transfer.prepareCount() == 0)
        #expect(await transfer.endCount() == 0)
        #expect(await transfer.releaseCount() == 0)
        #expect((await coordinator.snapshot()).phase == .outcomeUnknown)
    }

    @Test
    func restartRefreshPublishesPendingActivationBeforeInstall() async throws {
        let pending = updateActivationRecord()
        let journal = UpdateJournalDouble(record: pending)
        let transfer = FirmwareTransferDouble()
        let inspector = FirmwareDeviceInspectorDouble()
        let restarted = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: journal
        )

        let snapshot = await restarted.refreshActivationStatus()

        #expect(snapshot.phase == .outcomeUnknown)
        #expect(snapshot.targetPartition == pending.targetPartition)
        #expect(snapshot.failure?.requiresReconciliation == true)
        #expect(await transfer.prepareCount() == 0)
        #expect(await transfer.endCount() == 0)
        #expect(await transfer.releaseCount() == 0)
        // When the device cannot be read, refresh only makes an observation attempt and does not rewrite the pending intent.
        #expect(await inspector.inspectionCount() >= 1)
    }

    @Test
    func startupRefreshWithEmptyJournalRemainsIdleWithoutDeviceIO() async throws {
        let journal = UpdateJournalDouble()
        let transfer = FirmwareTransferDouble()
        let inspector = FirmwareDeviceInspectorDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: journal
        )

        let snapshot = await coordinator.refreshActivationStatus()

        #expect(snapshot == .idle)
        #expect(await transfer.prepareCount() == 0)
        #expect(await transfer.endCount() == 0)
        #expect(await transfer.releaseCount() == 0)
        #expect(await inspector.inspectionCount() == 0)
    }

    @Test
    func startupRefreshWithUnreadableJournalFailsClosedWithoutDeviceIO() async throws {
        let journal = UpdateJournalDouble(loadError: UpdateTestError.journalUnreadable)
        let transfer = FirmwareTransferDouble()
        let inspector = FirmwareDeviceInspectorDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: journal
        )

        let snapshot = await coordinator.refreshActivationStatus()

        #expect(snapshot.phase == .outcomeUnknown)
        #expect(snapshot.image == nil)
        #expect(snapshot.progress == nil)
        #expect(snapshot.targetPartition == nil)
        #expect(snapshot.failure?.description.contains("journal unreadable") == true)
        #expect(snapshot.failure?.requiresReconciliation == true)
        #expect(await transfer.prepareCount() == 0)
        #expect(await transfer.endCount() == 0)
        #expect(await transfer.releaseCount() == 0)
        #expect(await inspector.inspectionCount() == 0)
    }

    @Test
    func snapshotStreamStartsWithCurrentStateAndPublishesRefreshCommit() async throws {
        let pending = updateActivationRecord()
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: FirmwareTransferDouble(),
            deviceInspector: FirmwareDeviceInspectorDouble(),
            activationJournal: UpdateJournalDouble(record: pending)
        )
        let stream = await coordinator.makeSnapshotStream()
        var iterator = stream.makeAsyncIterator()

        #expect(await iterator.next() == .idle)

        let refreshed = await coordinator.refreshActivationStatus()
        #expect(await iterator.next() == refreshed)
        #expect(refreshed.phase == .outcomeUnknown)
        #expect(refreshed.targetPartition == pending.targetPartition)
    }

    @Test
    func delayedStartupRefreshExcludesInstallAndReconciliationUntilSnapshotCommit() async throws {
        let pending = updateActivationRecord()
        let journal = UpdateJournalDouble(record: pending, blockFirstLoad: true)
        let transfer = FirmwareTransferDouble()
        let inspector = FirmwareDeviceInspectorDouble(observation: updateDeviceObservation())
        let restarter = FirmwareDeviceRestarterDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() },
            restartDevice: { try await restarter.restartCurrentDevice() }
        )
        let refresh = Task { await coordinator.refreshActivationStatus() }
        await journal.waitUntilFirstLoadStarts()

        await #expect(throws: ScreenFirmwareUpdateError.installationAlreadyInProgress) {
            _ = try await coordinator.install(image: updateArtifact(byteCount: 32))
        }
        await #expect(throws: ScreenFirmwareActivationError.activationAlreadyInProgress) {
            _ = try await coordinator.reconcileCurrentDevice()
        }
        await #expect(throws: ScreenFirmwareDeviceInspectionError.maintenanceActive) {
            _ = try await coordinator.inspectCurrentDevice()
        }
        await #expect(throws: ScreenFirmwareDeviceRestartError.operationAlreadyInProgress) {
            try await coordinator.restartCurrentDevice()
        }
        #expect(await transfer.prepareCount() == 0)
        #expect(await restarter.restartCount() == 0)

        await journal.resumeFirstLoad()
        let snapshot = await refresh.value
        // When the device evidence is complete, refresh converges directly to installed and no longer keeps the pending-confirmation state.
        #expect(snapshot == .idle)
        #expect(await journal.current() == nil)
        #expect(await coordinator.snapshot() == snapshot)
    }
    @Test
    func transferFailureReleasesWithoutJournalOrEnd() async throws {
        let journal = UpdateJournalDouble()
        let transfer = FirmwareTransferDouble(prepareError: UpdateTestError.transferFailed)
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(),
            activationJournal: journal
        )

        await #expect(throws: ScreenFirmwareUpdateError.transferFailed(
            UpdateTestError.transferFailed.localizedDescription
        )) {
            try await coordinator.install(image: updateArtifact(byteCount: 32))
        }
        #expect(await journal.current() == nil)
        #expect(await transfer.endCount() == 0)
        #expect(await transfer.releaseCount() == 1)
        let snapshot = await coordinator.snapshot()
        #expect(snapshot.phase == .failed)
        #expect(snapshot.failure?.requiresReconciliation == false)
    }

    @Test
    func uncertainEndPersistsJournalReleasesAndBlocksNextInstall() async throws {
        let journal = UpdateJournalDouble()
        let transfer = FirmwareTransferDouble(endError: UpdateTestError.endUncertain)
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(),
            activationJournal: journal
        )

        await #expect(throws: ScreenFirmwareActivationError.self) {
            try await coordinator.install(image: updateArtifact(byteCount: 64))
        }
        let pending = try #require(await journal.current())
        #expect(await transfer.endCount() == 1)
        #expect(await transfer.releaseCount() == 1)
        #expect((await coordinator.snapshot()).phase == .outcomeUnknown)

        await #expect(throws: ScreenFirmwareUpdateError.activationBlocked(.outcomeUnknown(pending))) {
            try await coordinator.install(image: updateArtifact(byteCount: 64))
        }
        #expect(await transfer.prepareCount() == 1)
        #expect(await transfer.endCount() == 1)
        #expect(await transfer.releaseCount() == 1)
    }

    @Test
    func concurrentInstallIsRejectedWithoutSecondPrepare() async throws {
        let journal = UpdateJournalDouble()
        let transfer = FirmwareTransferDouble(blockPreparation: true)
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: FirmwareDeviceInspectorDouble(),
            activationJournal: journal
        )
        let first = Task {
            try await coordinator.install(image: updateArtifact(byteCount: 48))
        }
        await transfer.waitUntilPreparationStarts()

        await #expect(throws: ScreenFirmwareUpdateError.installationAlreadyInProgress) {
            try await coordinator.install(image: updateArtifact(byteCount: 48))
        }
        #expect(await transfer.prepareCount() == 1)

        await transfer.resumePreparation()
        _ = try await first.value
    }
    @Test
    func cancelledInspectionReleasesOperationReservation() async throws {
        let inspector = CancellableFirmwareDeviceInspectorDouble(
            observation: updateDeviceObservation(version: "2.4.0")
        )
        let transfer = FirmwareTransferDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: UpdateJournalDouble()
        )
        let inspection = Task { try await coordinator.inspectCurrentDevice() }
        await inspector.waitUntilFirstInspectionStarts()

        await #expect(throws: ScreenFirmwareUpdateError.installationAlreadyInProgress) {
            _ = try await coordinator.install(image: updateArtifact(byteCount: 32))
        }
        #expect(await transfer.prepareCount() == 0)

        inspection.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await inspection.value
        }

        _ = try await coordinator.install(image: updateArtifact(byteCount: 32))
        #expect(await transfer.prepareCount() == 1)
    }
    @Test
    func reconcileCurrentDeviceInspectsThenResolvesPendingActivation() async throws {
        let record = updateActivationRecord()
        let journal = UpdateJournalDouble(record: record)
        let inspector = FirmwareDeviceInspectorDouble(observation: updateDeviceObservation())
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: FirmwareTransferDouble(),
            deviceInspector: inspector,
            activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() }
        )

        let confirmation = try await coordinator.reconcileCurrentDevice()

        #expect(confirmation.operationID == record.operationID)
        #expect(confirmation.observation == updateDeviceObservation())
        #expect(await inspector.inspectionCount() == 1)
        #expect(await journal.current() == nil)
        #expect(await coordinator.snapshot() == .idle)
    }

    @Test
    func confirmedRollbackBecomesNonBlockingFailedSnapshot() async throws {
        let record = updateActivationRecord()
        let journal = UpdateJournalDouble(record: record)
        let observation = ScreenFirmwareDeviceObservation(
            bindingGeneration: .init(rawValue: 4),
            applicationName: record.imageProjectName,
            version: "2.4.0",
            runningPartition: "ota_0",
            configuredPartition: "ota_0",
            health: .init(
                state: "valid",
                pendingVerify: false,
                recovered: true,
                lastInvalidPartition: record.targetPartition
            )
        )
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: FirmwareTransferDouble(),
            deviceInspector: FirmwareDeviceInspectorDouble(observation: observation),
            activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() }
        )

        await #expect(throws: ScreenFirmwareActivationError.activationRolledBack(
            targetPartition: record.targetPartition
        )) {
            _ = try await coordinator.reconcileCurrentDevice()
        }

        #expect(await journal.current() == nil)
        let snapshot = await coordinator.snapshot()
        #expect(snapshot.phase == .failed)
        #expect(snapshot.targetPartition == record.targetPartition)
        #expect(snapshot.failure?.requiresReconciliation == false)
    }

    @Test
    func noPendingActivationDoesNotInspectDevice() async throws {
        let inspector = FirmwareDeviceInspectorDouble(observation: updateDeviceObservation())
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: FirmwareTransferDouble(),
            deviceInspector: inspector,
            activationJournal: UpdateJournalDouble(),
            currentScreenEndpoint: { updateReadyScreenEndpoint() }
        )

        await #expect(throws: ScreenFirmwareActivationError.noPendingActivation) {
            _ = try await coordinator.reconcileCurrentDevice()
        }
        #expect(await inspector.inspectionCount() == 0)
    }

    @Test
    func inspectionFailurePreservesPendingJournalAndBlockedSnapshot() async throws {
        let journal = UpdateJournalDouble()
        let inspector = FirmwareDeviceInspectorDouble()
        let artifact = updateArtifact(byteCount: 64)
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: FirmwareTransferDouble(),
            deviceInspector: inspector,
            activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() }
        )
        let record = try await coordinator.install(image: artifact)
        await inspector.setError(ScreenFirmwareDeviceInspectionError.responseTimeout)

        await #expect(throws: ScreenFirmwareDeviceInspectionError.responseTimeout) {
            _ = try await coordinator.reconcileCurrentDevice()
        }
        #expect(await journal.current() == record)
        let snapshot = await coordinator.snapshot()
        #expect(snapshot.phase == .outcomeUnknown)
        #expect(snapshot.image == artifact.metadata)
        #expect(snapshot.targetPartition == record.targetPartition)
        #expect(snapshot.failure?.description == ScreenFirmwareDeviceInspectionError
            .responseTimeout.localizedDescription)
        #expect(snapshot.failure?.requiresReconciliation == true)
    }

    @Test
    func staleInspectedGenerationCannotResolvePendingActivation() async throws {
        let record = updateActivationRecord()
        let journal = UpdateJournalDouble(record: record)
        let staleObservation = updateDeviceObservation(generation: .init(rawValue: 3))
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: FirmwareTransferDouble(),
            deviceInspector: FirmwareDeviceInspectorDouble(observation: staleObservation),
            activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() }
        )

        await #expect(throws: ScreenFirmwareActivationError.deviceObservationNotCurrent(
            expected: EndpointBindingGeneration(rawValue: 4),
            received: EndpointBindingGeneration(rawValue: 3)
        )) {
            _ = try await coordinator.reconcileCurrentDevice()
        }
        #expect(await journal.current() == record)
        let snapshot = await coordinator.snapshot()
        #expect(snapshot.phase == .outcomeUnknown)
        #expect(snapshot.failure?.description == ScreenFirmwareActivationError
            .deviceObservationNotCurrent(
                expected: EndpointBindingGeneration(rawValue: 4),
                received: EndpointBindingGeneration(rawValue: 3)
            ).localizedDescription)
        #expect(snapshot.failure?.requiresReconciliation == true)
    }

    @Test
    func failedReconciliationDoesNotMixRejectedImageWithPendingActivation() async throws {
        let pending = updateActivationRecord()
        let journal = UpdateJournalDouble(record: pending)
        let rejectedImage = updateArtifact(byteCount: 64)
        let inspector = FirmwareDeviceInspectorDouble(
            error: ScreenFirmwareDeviceInspectionError.responseTimeout
        )
        let transfer = FirmwareTransferDouble()
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() }
        )

        await #expect(throws: ScreenFirmwareUpdateError.activationBlocked(.outcomeUnknown(pending))) {
            _ = try await coordinator.install(image: rejectedImage)
        }
        await #expect(throws: ScreenFirmwareDeviceInspectionError.responseTimeout) {
            _ = try await coordinator.reconcileCurrentDevice()
        }

        let snapshot = await coordinator.snapshot()
        #expect(snapshot.phase == .outcomeUnknown)
        #expect(snapshot.image == nil)
        #expect(snapshot.progress == nil)
        #expect(snapshot.targetPartition == pending.targetPartition)
        #expect(snapshot.failure?.description == ScreenFirmwareDeviceInspectionError
            .responseTimeout.localizedDescription)
        #expect(await transfer.prepareCount() == 0)
    }
    @Test
    func automaticInstallRestartsAndWaitsForAHealthyBinding() async throws {
        let transfer = FirmwareTransferDouble()
        let journal = UpdateJournalDouble()
        let pending = ScreenFirmwareDeviceObservation(
            bindingGeneration: .init(rawValue: 4),
            applicationName: "slashvibe_screen",
            version: "2.4.1",
            runningPartition: "ota_1",
            configuredPartition: "ota_1",
            health: .init(state: "pending_verify", pendingVerify: true)
        )
        let inspector = AutomaticActivationInspectorDouble(
            observations: [updateDeviceObservation(version: "2.4.0"), nil, pending, updateDeviceObservation()]
        )
        let restarter = FirmwareDeviceRestarterDouble(notReadyAttempts: 1)
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() },
            restartDevice: { try await restarter.restartCurrentDevice() },
            activationReconciliationAttempts: 3,
            activationReconciliationDelayNanoseconds: 0,
            sleep: { _ in }
        )

        let result = try await coordinator.installAndActivate(
            image: updateArtifact(byteCount: 32)
        )

        #expect(result.confirmation.observation == updateDeviceObservation())
        #expect(await restarter.restartCount() == 2)
        #expect(await inspector.inspectionCount() == 4)
        #expect(await journal.current() == nil)
        #expect(await coordinator.snapshot() == .idle)
    }

    /// The quota for re-sending a restart is consumed only by restart commands actually written out: a send failure (unreadable during the device restart window)
    /// is not counted, and the next observation round continues re-sending.
    @Test
    func committedRestartSendFailuresDoNotConsumeTheRestartBudget() async throws {
        let transfer = FirmwareTransferDouble()
        let journal = UpdateJournalDouble()
        let inspector = AutomaticActivationInspectorDouble(observations: [
            updateDeviceObservation(version: "2.4.0"),
            awaitingRestartObservation(),
            awaitingRestartObservation(),
            awaitingRestartObservation(),
            awaitingRestartObservation(),
            awaitingRestartObservation(),
        ])
        let restarter = ScriptedRestarterDouble(results: [
            .success(()),
            .failure(ScreenFirmwareDeviceRestartError.deviceNotReady),
            .failure(ScreenFirmwareDeviceRestartError.deviceNotReady),
            .success(()),
            .success(()),
        ])
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: journal,
            currentScreenEndpoint: { updateReadyScreenEndpoint() },
            restartDevice: { try await restarter.restartCurrentDevice() },
            activationReconciliationAttempts: 5,
            activationReconciliationDelayNanoseconds: 0,
            sleep: { _ in }
        )

        await #expect(throws: (any Error).self) {
            try await coordinator.installAndActivate(image: updateArtifact(byteCount: 32))
        }

        #expect(await restarter.callCount() == 5)
        #expect(await coordinator.snapshot().phase == .outcomeUnknown)
        #expect(await journal.current() != nil)
    }
    @Test
    func automaticActivationInheritsReservationForRestartAndReconciliation() async throws {
        let transfer = FirmwareTransferDouble()
        let inspector = AutomaticActivationInspectorDouble(
            observations: [updateDeviceObservation(version: "2.4.0"), updateDeviceObservation()]
        )
        let restarter = FirmwareDeviceRestarterDouble(blockRestart: true)
        let coordinator = ScreenFirmwareUpdateCoordinator(
            transfer: transfer,
            deviceInspector: inspector,
            activationJournal: UpdateJournalDouble(),
            currentScreenEndpoint: { updateReadyScreenEndpoint() },
            restartDevice: { try await restarter.restartCurrentDevice() },
            activationReconciliationAttempts: 1,
            activationReconciliationDelayNanoseconds: 0,
            sleep: { _ in }
        )
        let activation = Task {
            try await coordinator.installAndActivate(image: updateArtifact(byteCount: 32))
        }
        await restarter.waitUntilRestartStarts()

        await #expect(throws: ScreenFirmwareUpdateError.installationAlreadyInProgress) {
            _ = try await coordinator.install(image: updateArtifact(byteCount: 32))
        }
        await #expect(throws: ScreenFirmwareActivationError.activationAlreadyInProgress) {
            _ = try await coordinator.reconcileCurrentDevice()
        }
        #expect(await transfer.prepareCount() == 1)
        #expect(await inspector.inspectionCount() == 1)

        await restarter.resumeRestart()
        let result = try await activation.value
        #expect(result.confirmation.observation == updateDeviceObservation())
        #expect(await restarter.restartCount() == 1)
        #expect(await inspector.inspectionCount() == 2)
    }
}

actor AutomaticActivationInspectorDouble: ScreenFirmwareDeviceInspector {
    private var observations: [ScreenFirmwareDeviceObservation?]
    private var count = 0

    init(observations: [ScreenFirmwareDeviceObservation?]) {
        self.observations = observations
    }

    func queryRunningFirmwareVersion() throws -> String { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func inspectCurrentDevice() throws -> ScreenFirmwareDeviceObservation {
        count += 1
        guard !observations.isEmpty,
              let observation = observations.removeFirst() else {
            throw ScreenFirmwareDeviceInspectionError.deviceNotReady
        }
        return observation
    }

    func inspectionCount() -> Int { count }
}

/// Collect snapshot phases across tasks: a Task closure must not capture mutable local variables, so a lock carries the out-of-body mutate.
/// Restart results scripted one by one: calling again after the script is exhausted triggers preconditionFailure.
actor ScriptedRestarterDouble: ScreenFirmwareDeviceRestartPort {
    private var results: [Result<Void, any Error>]
    private var count = 0

    init(results: [Result<Void, any Error>]) {
        self.results = results
    }

    func restartCurrentDevice() async throws {
        count += 1
        guard !results.isEmpty else {
            preconditionFailure("Unexpected restart call #\(count) beyond the script")
        }
        try results.removeFirst().get()
    }

    func callCount() -> Int { count }
}

actor FirmwareDeviceRestarterDouble: ScreenFirmwareDeviceRestartPort {
    private let failure: (any Error)?
    private var notReadyAttempts: Int
    private let blockRestart: Bool
    private var count = 0
    private var restartStarted = false
    private var restartContinuation: CheckedContinuation<Void, Never>?

    init(notReadyAttempts: Int = 0, blockRestart: Bool = false, failure: (any Error)? = nil) {
        self.failure = failure
        self.notReadyAttempts = notReadyAttempts
        self.blockRestart = blockRestart
    }

    func restartCurrentDevice() async throws {
        count += 1
        restartStarted = true
        if blockRestart {
            await withCheckedContinuation { restartContinuation = $0 }
        }
        if let failure { throw failure }
        if notReadyAttempts > 0 {
            notReadyAttempts -= 1
            throw ScreenFirmwareDeviceRestartError.deviceNotReady
        }
    }

    func restartCount() -> Int { count }

    func waitUntilRestartStarts() async {
        while !restartStarted { await Task.yield() }
    }

    func resumeRestart() {
        restartContinuation?.resume()
        restartContinuation = nil
    }
}

actor CancellableFirmwareDeviceInspectorDouble: ScreenFirmwareDeviceInspector {
    private let observation: ScreenFirmwareDeviceObservation
    private var count = 0
    private var firstInspectionStarted = false

    init(observation: ScreenFirmwareDeviceObservation) {
        self.observation = observation
    }

    func queryRunningFirmwareVersion() async throws -> String { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        count += 1
        if count == 1 {
            firstInspectionStarted = true
            try await Task.sleep(nanoseconds: UInt64.max)
        }
        return observation
    }

    func waitUntilFirstInspectionStarts() async {
        while !firstInspectionStarted { await Task.yield() }
    }
}

actor FirmwareDeviceInspectorDouble: ScreenFirmwareDeviceInspector {
    private let observation: ScreenFirmwareDeviceObservation?
    private var error: (any Error)?
    private let blockInspection: Bool
    private var count = 0
    private var inspectionStarted = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(
        observation: ScreenFirmwareDeviceObservation? = updateDeviceObservation(version: "2.4.0"),
        error: (any Error)? = nil,
        blockInspection: Bool = false
    ) {
        self.observation = observation
        self.error = error
        self.blockInspection = blockInspection
    }

    func setError(_ error: any Error) { self.error = error }

    func queryRunningFirmwareVersion() async throws -> String { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        count += 1
        inspectionStarted = true
        if blockInspection {
            await withCheckedContinuation { continuation = $0 }
        }
        if let error { throw error }
        guard let observation else {
            throw ScreenFirmwareDeviceInspectionError.deviceNotReady
        }
        return observation
    }

    func inspectionCount() -> Int { count }

    func waitUntilInspectionStarts() async {
        while !inspectionStarted { await Task.yield() }
    }

    func resumeInspection() {
        continuation?.resume()
        continuation = nil
    }
}

actor FirmwareTransferDouble: ScreenFirmwareTransferPort {
    private let prepareError: (any Error)?
    private let endError: (any Error)?
    private let blockPreparation: Bool

    private var contents: Data?
    private var preparationCount = 0
    private var recordedEndCount = 0
    private var recordedReleaseCount = 0
    private var preparationStarted = false
    private var preparationContinuation: CheckedContinuation<Void, Never>?

    init(
        prepareError: (any Error)? = nil,
        endError: (any Error)? = nil,
        blockPreparation: Bool = false
    ) {
        self.prepareError = prepareError
        self.endError = endError
        self.blockPreparation = blockPreparation
    }

    func prepare(
        image: ScreenFirmwareImageArtifact,
        progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void
    ) async throws -> ScreenFirmwarePreparedTransfer {
        preparationCount += 1
        preparationStarted = true
        contents = image.contents
        if blockPreparation {
            await withCheckedContinuation { continuation in
                preparationContinuation = continuation
            }
        }
        if let prepareError { throw prepareError }
        await progress(.init(
            completedByteCount: image.contents.count / 2,
            totalByteCount: image.contents.count
        ))
        await progress(.init(
            completedByteCount: image.contents.count,
            totalByteCount: image.contents.count
        ))
        return ScreenFirmwarePreparedTransfer(
            targetPartition: "ota_1",
            progress: .init(
                completedByteCount: image.contents.count,
                totalByteCount: image.contents.count
            )
        )
    }

    func sendActivationEnd() throws {
        recordedEndCount += 1
        if let endError { throw endError }
    }

    func release() {
        recordedReleaseCount += 1
    }

    func waitUntilPreparationStarts() async {
        while !preparationStarted { await Task.yield() }
    }

    func resumePreparation() {
        preparationContinuation?.resume()
        preparationContinuation = nil
    }

    func receivedContents() -> Data? { contents }
    func prepareCount() -> Int { preparationCount }
    func endCount() -> Int { recordedEndCount }
    func releaseCount() -> Int { recordedReleaseCount }
}

actor UpdateJournalDouble: ScreenFirmwareActivationJournalStore {
    private var record: ScreenFirmwareActivationRecord?
    private let loadError: (any Error)?
    private let blockFirstLoad: Bool
    private var recordedLoadCount = 0
    private var firstLoadStarted = false
    private var firstLoadContinuation: CheckedContinuation<Void, Never>?

    init(
        record: ScreenFirmwareActivationRecord? = nil,
        loadError: (any Error)? = nil,
        blockFirstLoad: Bool = false
    ) {
        self.record = record
        self.loadError = loadError
        self.blockFirstLoad = blockFirstLoad
    }

    func load() async throws -> ScreenFirmwareActivationRecord? {
        recordedLoadCount += 1
        firstLoadStarted = true
        if blockFirstLoad, recordedLoadCount == 1 {
            await withCheckedContinuation { firstLoadContinuation = $0 }
        }
        if let loadError { throw loadError }
        return record
    }

    func reserve(
        _ record: ScreenFirmwareActivationRecord
    ) -> ScreenFirmwareActivationReservation {
        if let existing = self.record { return .existing(existing) }
        self.record = record
        return .reserved
    }

    func resolve(operationID: UUID) -> Bool {
        guard record?.operationID == operationID else { return false }
        record = nil
        return true
    }

    func current() -> ScreenFirmwareActivationRecord? { record }
    func loadCount() -> Int { recordedLoadCount }

    func waitUntilFirstLoadStarts() async {
        while !firstLoadStarted { await Task.yield() }
    }

    func resumeFirstLoad() {
        firstLoadContinuation?.resume()
        firstLoadContinuation = nil
    }
}

enum UpdateTestError: Error, LocalizedError {
    case transferFailed
    case endUncertain
    case journalUnreadable

    var errorDescription: String? {
        switch self {
        case .transferFailed: "transfer failed"
        case .endUncertain: "end outcome uncertain"
        case .journalUnreadable: "journal unreadable"
        }
    }
}

private func updateArtifact(byteCount: Int) -> ScreenFirmwareImageArtifact {
    let contents = Data((0..<byteCount).map { UInt8($0 % 251) })
    return ScreenFirmwareImageArtifact(
        metadata: ScreenFirmwareImageMetadata(
            url: URL(fileURLWithPath: "/tmp/screen.bin"),
            displayName: "screen.bin",
            projectName: "slashvibe_screen",
            version: "2.4.1",
            buildDate: "Aug 13 2026 20:00:00",
            byteCount: byteCount,
            sha256: SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
        ),
        contents: contents
    )
}

private func updateActivationRecord() -> ScreenFirmwareActivationRecord {
    ScreenFirmwareActivationRecord(
        operationID: UUID(uuidString: "DB1D0384-8BA0-4630-881D-03D64538B60C")!,
        imageSHA256: String(repeating: "ab", count: 32),
        imageProjectName: "slashvibe_screen",
        imageVersion: "2.4.1",
        imageByteCount: 32,
        targetPartition: "ota_1",
        createdAt: Date(timeIntervalSince1970: 100)
    )
}

private func updateDeviceObservation(
    generation: EndpointBindingGeneration = .init(rawValue: 4),
    version: String = "2.4.1"
) -> ScreenFirmwareDeviceObservation {
    ScreenFirmwareDeviceObservation(
        bindingGeneration: generation,
        applicationName: "slashvibe_screen",
        version: version,
        runningPartition: "ota_1",
        configuredPartition: "ota_1",
        health: .init(state: "valid", pendingVerify: false)
    )
}

/// Observation where boot already points at the target slot (ota_1) while the device is still running in the original slot: verdict is awaitingRestart.
private func awaitingRestartObservation() -> ScreenFirmwareDeviceObservation {
    ScreenFirmwareDeviceObservation(
        bindingGeneration: .init(rawValue: 4),
        applicationName: "slashvibe_screen",
        version: "2.4.0",
        runningPartition: "ota_0",
        configuredPartition: "ota_1",
        health: .init(state: "valid", pendingVerify: false)
    )
}

private func updateReadyScreenEndpoint() -> DeviceEndpointSnapshot {
    DeviceEndpointSnapshot(
        descriptor: EndpointDescriptor(
            logicalEndpointID: LogicalEndpointID(rawValue: "primary-screen"),
            role: .screen
        ),
        bindingGeneration: EndpointBindingGeneration(rawValue: 4),
        status: .ready
    )
}
