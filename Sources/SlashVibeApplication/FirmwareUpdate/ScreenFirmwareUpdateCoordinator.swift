import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public actor ScreenFirmwareUpdateCoordinator {
    /// Maximum number of restarts to resend after END is committed; shared by the refresh path and post-install verification.
    private static let maximumCommittedRestarts = 2

    private struct OperationReservation: Equatable, Sendable {
        enum Kind: Sendable {
            case install
            case inspect
            case restart
            case reconcile
            case refresh
            case automaticActivation
            case peripheralMaintenance
        }

        let id: UUID
        let kind: Kind
    }

    private let validatePeripheralActivation: @Sendable () async throws -> Void
    private let transfer: any ScreenFirmwareTransferPort
    private let deviceInspector: any ScreenFirmwareDeviceInspector
    private let restartDevice: @Sendable () async throws -> Void
    private let activationCoordinator: ScreenFirmwareActivationCoordinator
    private let currentScreenEndpoint: @Sendable () async -> DeviceEndpointSnapshot?
    private let activationReconciliationAttempts: Int
    /// Number of convergence observations on the refresh path: shorter than the post-install reconciliation loop, to avoid occupying the maintenance session for long when the page opens.
    private let activationConvergenceAttempts: Int
    private let activationReconciliationDelayNanoseconds: UInt64
    private let sleep: @Sendable (UInt64) async throws -> Void

    private var workflowReservation: UUID?
    private var activeOperation: OperationReservation?
    private var refreshWaiters: [
        CheckedContinuation<ScreenFirmwareUpdateSnapshot, Never>
    ] = []
    private var snapshotContinuations: [
        UUID: AsyncStream<ScreenFirmwareUpdateSnapshot>.Continuation
    ] = [:]
    private var currentSnapshot = ScreenFirmwareUpdateSnapshot.idle {
        didSet {
            guard oldValue != currentSnapshot else { return }
            for continuation in snapshotContinuations.values {
                continuation.yield(currentSnapshot)
            }
        }
    }

    public init(
        transfer: any ScreenFirmwareTransferPort,
        deviceInspector: any ScreenFirmwareDeviceInspector,
        activationJournal: any ScreenFirmwareActivationJournalStore,
        currentScreenEndpoint: @escaping @Sendable () async -> DeviceEndpointSnapshot? = { nil },
        restartDevice: @escaping @Sendable () async throws -> Void = {
            throw ScreenFirmwareDeviceRestartError.deviceNotReady
        },
        validatePeripheralActivation: @escaping @Sendable () async throws -> Void = {},
        activationReconciliationAttempts: Int = 120,
        activationConvergenceAttempts: Int = 3,
        activationReconciliationDelayNanoseconds: UInt64 = 500_000_000,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = {
            try await Task.sleep(nanoseconds: $0)
        }
    ) {
        self.validatePeripheralActivation = validatePeripheralActivation
        self.transfer = transfer
        self.deviceInspector = deviceInspector
        self.restartDevice = restartDevice
        self.currentScreenEndpoint = currentScreenEndpoint
        self.activationReconciliationAttempts = max(1, activationReconciliationAttempts)
        self.activationConvergenceAttempts = max(1, activationConvergenceAttempts)
        self.activationReconciliationDelayNanoseconds = activationReconciliationDelayNanoseconds
        self.sleep = sleep
        activationCoordinator = ScreenFirmwareActivationCoordinator(
            journal: activationJournal,
            endSender: transfer,
            currentScreenEndpoint: currentScreenEndpoint
        )
    }

    public func withFirmwareWorkflow<T: Sendable>(
        _ operation: @Sendable (UUID) async throws -> T
    ) async throws -> T {
        guard activeOperation == nil, workflowReservation == nil else { throw DeviceFirmwareUpdateError.busy }
        let id = UUID()
        workflowReservation = id
        defer { workflowReservation = nil }
        let status = await activationCoordinator.status()
        guard !status.blocksInstallation else { throw ScreenFirmwareUpdateError.activationBlocked(status) }
        return try await operation(id)
    }

    /// Shares admission with the existing P4 UI, including the interval after CDC release.
    public func withPeripheralMaintenance<T: Sendable>(
        workflowID: UUID? = nil,
        requiresResolvedActivation: Bool = true,
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        guard let reservation = reserveOperation(.peripheralMaintenance, workflowID: workflowID) else {
            throw DeviceFirmwareUpdateError.busy
        }
        defer { releaseOperation(reservation) }
        if requiresResolvedActivation {
            let status = await activationCoordinator.status()
            guard !status.blocksInstallation else { throw ScreenFirmwareUpdateError.activationBlocked(status) }
        }
        return try await operation()
    }

    public func snapshot() -> ScreenFirmwareUpdateSnapshot {
        currentSnapshot
    }

    public func resetFailedUpdate() async throws {
        guard let reservation = reserveOperation(.reconcile) else {
            throw ScreenFirmwareUpdateError.installationAlreadyInProgress
        }
        defer { releaseOperation(reservation) }
        try await activationCoordinator.archiveFailedUpdate()
        currentSnapshot = .idle
    }

    func pendingRefreshWaiterCount() -> Int {
        refreshWaiters.count
    }

    public func makeSnapshotStream() -> AsyncStream<ScreenFirmwareUpdateSnapshot> {
        let id = UUID()
        let initial = currentSnapshot
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            snapshotContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSnapshotContinuation(id) }
            }
            continuation.yield(initial)
        }
    }

    private func removeSnapshotContinuation(_ id: UUID) {
        snapshotContinuations.removeValue(forKey: id)
    }

    @discardableResult
    public func refreshActivationStatus() async -> ScreenFirmwareUpdateSnapshot {
        if activeOperation?.kind == .refresh {
            return await withCheckedContinuation { continuation in
                refreshWaiters.append(continuation)
            }
        }
        guard let reservation = reserveOperation(.refresh) else {
            return currentSnapshot
        }

        let status = await convergePendingActivation(
            status: await activationCoordinator.status(), reservation: reservation)
        switch status {
        case .clear:
            if currentSnapshot.phase == .outcomeUnknown {
                currentSnapshot = .idle
            }
        case .outcomeUnknown(let record):
            // When the device cannot be observed, keep the intent and the UI presents it as "incomplete"; after reconnecting, the next refresh converges automatically.
            currentSnapshot = unresolvedSnapshot(record: record)
        case .journalUnreadable(let detail):
            await discardUnreadableJournal(detail: detail)
        }
        releaseOperation(reservation)
        let snapshot = currentSnapshot
        let waiters = refreshWaiters
        refreshWaiters.removeAll(keepingCapacity: true)
        for waiter in waiters {
            waiter.resume(returning: snapshot)
        }
        return snapshot
    }

    @discardableResult
    public func install(
        image: ScreenFirmwareImageArtifact,
        assets: ScreenUIAssetArtifact? = nil
    ) async throws -> ScreenFirmwareActivationRecord {
        guard let reservation = reserveOperation(.install) else {
            throw ScreenFirmwareUpdateError.installationAlreadyInProgress
        }
        defer { releaseOperation(reservation) }
        return try await performInstall(image: image, assets: assets, reservation: reservation)
    }

    private func performInstall(
        image: ScreenFirmwareImageArtifact,
        assets: ScreenUIAssetArtifact? = nil,
        reservation: OperationReservation
    ) async throws -> ScreenFirmwareActivationRecord {
        precondition(activeOperation == reservation)
        try await validatePeripheralActivation()

        let activationStatus = await activationCoordinator.status()
        guard !activationStatus.blocksInstallation else {
            let error = ScreenFirmwareUpdateError.activationBlocked(activationStatus)
            currentSnapshot = failedSnapshot(
                image: image.metadata,
                progress: nil,
                targetPartition: nil,
                error: error,
                requiresReconciliation: true
            )
            throw error
        }

        currentSnapshot = ScreenFirmwareUpdateSnapshot(
            phase: .preparing,
            image: image.metadata,
            progress: ScreenFirmwareTransferProgress(
                completedByteCount: 0,
                totalByteCount: image.contents.count + (assets?.contents.count ?? 0)
            ),
            targetPartition: nil,
            failure: nil
        )

        do {
            // When the reported version is parseable, same-version/downgrade is refused (the resource package binding requires an App version bump, and the same-version App must not re-flash resources);
            // an unparseable report (old firmware does not report a version) is not subject to this — whether it is owing is decided by the planning layer from local records.
            let original = try await inspectAfterMaintenance()
            if let running = original.version, P4FirmwareVersion(string: running) != nil {
                try DeviceFirmwareVersionPolicy.requireNewerP4(candidate: image.metadata.version, running: running)
            }
            let progress: @Sendable (ScreenFirmwareTransferProgress) async -> Void = { [weak self, reservation] progress in
                await self?.publishProgress(progress, image: image.metadata, reservation: reservation)
            }
            let prepared: ScreenFirmwarePreparedTransfer
            if let assets {
                guard let bundleTransfer = transfer as? any ScreenFirmwareBundleTransferPort else {
                    throw ScreenUIAssetError.unsupportedDevice
                }
                prepared = try await bundleTransfer.prepareBundle(image: image, assets: assets, original: original,
                    beforeBegin: { [activationCoordinator] target, bundle in
                        try await activationCoordinator.reserveBundle(image: image.metadata, targetPartition: target, bundle: bundle)
                    }, progress: progress)
            } else {
                prepared = try await transfer.prepare(image: image, progress: progress)
            }
            currentSnapshot = ScreenFirmwareUpdateSnapshot(
                phase: .transferring,
                image: image.metadata,
                progress: prepared.progress,
                targetPartition: prepared.targetPartition,
                failure: nil
            )

            let record = try await activationCoordinator.sendActivationEndOnce(
                image: image.metadata,
                targetPartition: prepared.targetPartition,
                reservedBundleRecord: prepared.activationRecord
            )
            currentSnapshot = ScreenFirmwareUpdateSnapshot(
                phase: .awaitingReconciliation,
                image: image.metadata,
                progress: prepared.progress,
                targetPartition: prepared.targetPartition,
                failure: nil
            )
            await transfer.release()
            return record
        } catch {
            // Release the exclusive transport first, then query the real device state; an ordinary transport failure does not lock upgrades permanently.
            await transfer.release()
            let activationStatus = await convergePendingActivation(
                status: await activationCoordinator.status(), reservation: reservation)
            let requiresReconciliation = activationStatus.blocksInstallation
            // When reconciliation has already given a device-side conclusion (not in effect / rollback / abort), keep that description
            // and do not overwrite it with the transport layer's "commit result unknown".
            if requiresReconciliation || currentSnapshot.phase != .failed {
                currentSnapshot = failedSnapshot(
                    image: image.metadata,
                    progress: currentSnapshot.progress,
                    targetPartition: currentSnapshot.targetPartition,
                    error: error,
                    requiresReconciliation: requiresReconciliation
                )
            }
            if let updateError = error as? ScreenFirmwareUpdateError {
                throw updateError
            }
            if let activationError = error as? ScreenFirmwareActivationError {
                throw activationError
            }
            throw ScreenFirmwareUpdateError.transferFailed(error.localizedDescription)
        }
    }

    /// Complete one product-state update: transfer, activation reboot, wait for the new binding to be healthy, and converge the undecided intent.
    /// END is sent only once; failures after END are closed out by device observation — rollback, abort and not-in-effect throw a retryable failure directly,
    /// and the undecided intent is kept only when the device is unreadable or still self-verifying, left for the next observation to converge automatically.
    public func installAndActivate(
        image: ScreenFirmwareImageArtifact
    ) async throws -> (
        activation: ScreenFirmwareActivationRecord,
        confirmation: ScreenFirmwareActivationConfirmation
    ) {
        try await installAndActivate(image: image, assets: nil)
    }

    public func installAndActivate(
        image: ScreenFirmwareImageArtifact,
        assets: ScreenUIAssetArtifact?,
        workflowID: UUID? = nil
    ) async throws -> (
        activation: ScreenFirmwareActivationRecord,
        confirmation: ScreenFirmwareActivationConfirmation
    ) {
        guard let reservation = reserveOperation(.automaticActivation, workflowID: workflowID) else {
            throw ScreenFirmwareUpdateError.installationAlreadyInProgress
        }
        defer { releaseOperation(reservation) }

        let activation = try await performInstall(
            image: image,
            assets: assets,
            reservation: reservation
        )

        do {
            try await restartWhenReady(reservation: reservation)
            var restarts = 0
            var lastError: (any Error)?
            for attempt in 0..<activationReconciliationAttempts {
                if attempt > 0 {
                    try await sleep(activationReconciliationDelayNanoseconds)
                }
                do {
                    let confirmation = try await performReconciliation(
                        observation: { [deviceInspector] in
                            try await deviceInspector.inspectCurrentDevice()
                        },
                        reservation: reservation,
                        publishesPendingOutcome: false
                    )
                    return (activation, confirmation)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let error as ScreenFirmwareActivationError {
                    switch error {
                    case .activationAwaitingRestart:
                        guard let next = await attemptCommittedRestart(restarts) else {
                            lastError = error
                            continue
                        }
                        restarts = next
                    case .activationRolledBack, .activationAborted, .activationNotApplied,
                         .noPendingActivation, .activationJournalUnreadable:
                        // The conclusion is clear: this install did not take, so return a retryable failure immediately instead of idly waiting until timeout.
                        throw error
                    default:
                        lastError = error
                    }
                } catch {
                    lastError = error
                }
            }
            throw lastError ?? ScreenFirmwareDeviceInspectionError.responseTimeout
        } catch {
            switch error {
            case ScreenFirmwareActivationError.activationRolledBack,
                 ScreenFirmwareActivationError.activationAborted,
                 ScreenFirmwareActivationError.activationNotApplied:
                // The journal was cleared when the conclusion was produced, and it is presented as a retryable failure.
                throw error
            default:
                // A transport-layer error does not override the reconciliation conclusion: only when the intent is still undecided is it marked pending confirmation.
                if await activationCoordinator.status().blocksInstallation {
                    currentSnapshot = blockedSnapshot(
                        targetPartition: activation.targetPartition,
                        error: error,
                        preservingCurrentDetails: true
                    )
                }
                throw error
            }
        }
    }

    private func restartWhenReady(
        reservation: OperationReservation
    ) async throws {
        precondition(activeOperation == reservation)
        for attempt in 0..<activationReconciliationAttempts {
            if attempt > 0 {
                try await sleep(activationReconciliationDelayNanoseconds)
            }
            do {
                try await restartDevice()
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ScreenFirmwareDeviceRestartError {
                switch error {
                case .deviceNotReady, .maintenanceActive:
                    if attempt + 1 == activationReconciliationAttempts {
                        throw error
                    }
                case .operationAlreadyInProgress, .responseTimeout,
                     .bindingChanged, .writeFailed:
                    // These outcomes can mean bytes reached the device. Replaying
                    // restart would be unsafe; preserve the activation journal.
                    throw error
                }
            }
        }
    }

    public func restartCurrentDevice() async throws {
        guard let reservation = reserveOperation(.restart) else {
            throw ScreenFirmwareDeviceRestartError.operationAlreadyInProgress
        }
        defer { releaseOperation(reservation) }
        try await validatePeripheralActivation()
        try await restartDevice()
    }

    @discardableResult
    public func reconcile(
        observation: ScreenFirmwareDeviceObservation
    ) async throws -> ScreenFirmwareActivationConfirmation {
        guard let reservation = reserveOperation(.reconcile) else {
            throw ScreenFirmwareActivationError.activationAlreadyInProgress
        }
        defer { releaseOperation(reservation) }
        return try await performReconciliation(
            observation: { observation },
            reservation: reservation
        )
    }

    @discardableResult
    public func reconcileCurrentDevice() async throws -> ScreenFirmwareActivationConfirmation {
        guard let reservation = reserveOperation(.reconcile) else {
            throw ScreenFirmwareActivationError.activationAlreadyInProgress
        }
        defer { releaseOperation(reservation) }
        return try await performReconciliation(
            observation: { [deviceInspector] in
                try await deviceInspector.inspectCurrentDevice()
            },
            reservation: reservation
        )
    }

    /// Read the Screen device evidence of the current binding, without requiring an activation journal to exist.
    /// This path reuses the coordinator's operation reservation and only calls the existing inspection port,
    /// and does not change the activation snapshot.
    public func inspectCurrentDevice(workflowID: UUID? = nil) async throws -> ScreenFirmwareDeviceInspection {
        guard let reservation = reserveOperation(.inspect, workflowID: workflowID) else {
            if activeOperation?.kind == .inspect {
                throw ScreenFirmwareDeviceInspectionError.inspectionAlreadyInProgress
            }
            throw ScreenFirmwareDeviceInspectionError.maintenanceActive
        }
        defer { releaseOperation(reservation) }
        let observation = try await inspectAfterMaintenance()
        let endpoint = await currentScreenEndpoint()
        guard endpoint == nil || endpoint?.bindingGeneration == observation.bindingGeneration else {
            throw ScreenFirmwareDeviceInspectionError.bindingChanged
        }
        return ScreenFirmwareDeviceInspection(
            observation: observation,
            deviceIdentity: endpoint?.descriptor.deviceInstanceIdentity,
            endpointStatus: endpoint?.status
        )
    }

    /// An undecided intent converges automatically at every observable moment: a conclusion read clears it, and failing to read keeps it.
    /// The conclusion always comes from device facts and does not wait for human confirmation.
    private func convergePendingActivation(
        status: ScreenFirmwareActivationStatus, reservation: OperationReservation
    ) async -> ScreenFirmwareActivationStatus {
        guard case .outcomeUnknown = status else { return status }
        var restarts = 0
        for attempt in 0..<activationConvergenceAttempts {
            if attempt > 0 {
                try? await sleep(activationReconciliationDelayNanoseconds)
            }
            do {
                _ = try await performReconciliation(
                    observation: { [self] in try await inspectAfterMaintenance() },
                    reservation: reservation,
                    publishesPendingOutcome: false
                )
                return await activationCoordinator.status()
            } catch is CancellationError {
                return await activationCoordinator.status()
            } catch ScreenFirmwareActivationError.activationAwaitingRestart {
                guard let next = await attemptCommittedRestart(restarts) else {
                    return await activationCoordinator.status()
                }
                restarts = next
            } catch ScreenFirmwareActivationError.reconciliationInconclusive {
                // While the device is still self-verifying (pending verify) there is briefly no answer; re-read once before concluding.
                if attempt + 1 >= activationConvergenceAttempts {
                    return await activationCoordinator.status()
                }
            } catch {
                return await activationCoordinator.status()
            }
        }
        return await activationCoordinator.status()
    }

    /// END was committed but the device did not reboot: reboot once more and then observe again. The count cap is shared by the two loops;
    /// quota is consumed only when the reboot command is actually written, and a send failure is left for the next observation round to retry.
    private func attemptCommittedRestart(_ restarts: Int) async -> Int? {
        guard restarts < Self.maximumCommittedRestarts else { return nil }
        do {
            try await restartDevice()
        } catch {
            return nil
        }
        return restarts + 1
    }

    /// When the journal cannot be read, the device observation prevails: archive the bad record and allow retry, so a corrupted file does not permanently lock installs.
    private func discardUnreadableJournal(detail: String) async {
        do {
            try await activationCoordinator.archiveFailedUpdate()
        } catch {
            currentSnapshot = blockedSnapshot(
                targetPartition: nil,
                error: ScreenFirmwareActivationError.activationJournalUnreadable(
                    "\(detail); archiving failed: \(error.localizedDescription)")
            )
            return
        }
        currentSnapshot = ScreenFirmwareUpdateSnapshot(
            phase: .failed,
            image: nil,
            progress: nil,
            targetPartition: nil,
            failure: ScreenFirmwareUpdateFailure(
                description: "The previous Screen firmware record was unreadable (\(detail)) and has been archived. You can retry the update.",
                requiresReconciliation: false,
                diagnostic: "activationJournalUnreadable(\(detail))"
            )
        )
    }

    private func performReconciliation(
        observation: @Sendable () async throws -> ScreenFirmwareDeviceObservation,
        reservation: OperationReservation,
        publishesPendingOutcome: Bool = true
    ) async throws -> ScreenFirmwareActivationConfirmation {
        precondition(activeOperation == reservation)

        do {
            switch await activationCoordinator.status() {
            case .clear:
                throw ScreenFirmwareActivationError.noPendingActivation
            case .journalUnreadable(let detail):
                throw ScreenFirmwareActivationError.activationJournalUnreadable(detail)
            case .outcomeUnknown:
                break
            }
            let observedDevice = try await observation()
            let confirmation = try await activationCoordinator.reconcile(
                observation: observedDevice
            )
            currentSnapshot = .idle
            return confirmation
        } catch {
            // An error with an undecided conclusion is an intermediate observation in the loop reconciliation: publishing a blocked snapshot would flash the waiting period into a
            // failure page, so the terminal state is left to the caller after the loop exits. A single manual reconciliation has no subsequent loop and is still published as undecided.
            if !publishesPendingOutcome,
               let activationError = error as? ScreenFirmwareActivationError,
               activationError.outcomeStillPending {
                throw error
            }
            let status = await activationCoordinator.status()
            if status.blocksInstallation {
                let pendingRecord: ScreenFirmwareActivationRecord? = {
                    if case .outcomeUnknown(let record) = status {
                        return record
                    }
                    return nil
                }()
                currentSnapshot = blockedSnapshot(
                    targetPartition: pendingRecord?.targetPartition,
                    error: error,
                    preservingCurrentDetails: pendingRecord.map(snapshotRepresents) ?? false
                )
            } else {
                switch error {
                case ScreenFirmwareActivationError.activationRolledBack(let targetPartition),
                     ScreenFirmwareActivationError.activationAborted(let targetPartition),
                     ScreenFirmwareActivationError.activationNotApplied(let targetPartition, _):
                    currentSnapshot = ScreenFirmwareUpdateSnapshot(
                        phase: .failed,
                        image: currentSnapshot.image,
                        progress: currentSnapshot.progress,
                        targetPartition: currentSnapshot.targetPartition ?? targetPartition,
                        failure: ScreenFirmwareUpdateFailure(
                            description: error.localizedDescription,
                            requiresReconciliation: false,
                            diagnostic: String(reflecting: error)
                        )
                    )
                default:
                    break
                }
            }
            throw error
        }
    }

    private func publishProgress(
        _ progress: ScreenFirmwareTransferProgress,
        image: ScreenFirmwareImageMetadata,
        reservation: OperationReservation
    ) {
        guard activeOperation == reservation else { return }
        currentSnapshot = ScreenFirmwareUpdateSnapshot(
            phase: .transferring,
            image: image,
            progress: progress,
            targetPartition: currentSnapshot.targetPartition,
            failure: nil
        )
    }

    private func inspectAfterMaintenance() async throws -> ScreenFirmwareDeviceObservation {
        // Maintenance checks intentionally restart the normal HostLink binding.
        for attempt in 0..<10 {
            do { return try await deviceInspector.inspectCurrentDevice() }
            catch ScreenFirmwareDeviceInspectionError.deviceNotReady {
                if attempt == 9 { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
                try await sleep(500_000_000)
            }
        }
        preconditionFailure("Bounded inspection loop must return or throw")
    }

    private func reserveOperation(
        _ kind: OperationReservation.Kind,
        workflowID: UUID? = nil
    ) -> OperationReservation? {
        guard activeOperation == nil, workflowReservation == nil || workflowReservation == workflowID else { return nil }
        let reservation = OperationReservation(id: UUID(), kind: kind)
        activeOperation = reservation
        return reservation
    }

    private func releaseOperation(_ reservation: OperationReservation) {
        precondition(activeOperation == reservation)
        activeOperation = nil
    }

    private func failedSnapshot(
        image: ScreenFirmwareImageMetadata,
        progress: ScreenFirmwareTransferProgress?,
        targetPartition: String?,
        error: any Error,
        requiresReconciliation: Bool
    ) -> ScreenFirmwareUpdateSnapshot {
        ScreenFirmwareUpdateSnapshot(
            phase: requiresReconciliation ? .outcomeUnknown : .failed,
            image: image,
            progress: progress,
            targetPartition: targetPartition,
            failure: ScreenFirmwareUpdateFailure(
                description: error.localizedDescription,
                requiresReconciliation: requiresReconciliation,
                diagnostic: String(reflecting: error)
            )
        )
    }

    private func snapshotRepresents(
        _ record: ScreenFirmwareActivationRecord
    ) -> Bool {
        guard let image = currentSnapshot.image else { return false }
        return currentSnapshot.targetPartition == record.targetPartition
            && image.sha256 == record.imageSHA256
            && image.projectName == record.imageProjectName
            && image.version == record.imageVersion
            && image.byteCount == record.imageByteCount
    }

    /// There is an undecided intent but the device cannot be observed this round. The conclusion is left to the next automatic check and does not require user confirmation.
    private func unresolvedSnapshot(record: ScreenFirmwareActivationRecord) -> ScreenFirmwareUpdateSnapshot {
        ScreenFirmwareUpdateSnapshot(
            phase: .outcomeUnknown,
            image: currentSnapshot.image,
            progress: currentSnapshot.progress,
            targetPartition: record.targetPartition,
            failure: ScreenFirmwareUpdateFailure(
                description: "Screen firmware \(record.imageVersion) is not confirmed on \(record.targetPartition) yet. Keep the device connected; the result is checked automatically on the next connection.",
                requiresReconciliation: true,
                diagnostic: "pendingActivation(\(record.operationID.uuidString), target: \(record.targetPartition))"
            )
        )
    }

    private func blockedSnapshot(
        targetPartition: String?,
        error: any Error,
        preservingCurrentDetails: Bool = false
    ) -> ScreenFirmwareUpdateSnapshot {
        ScreenFirmwareUpdateSnapshot(
            phase: .outcomeUnknown,
            image: preservingCurrentDetails ? currentSnapshot.image : nil,
            progress: preservingCurrentDetails ? currentSnapshot.progress : nil,
            targetPartition: preservingCurrentDetails
                ? currentSnapshot.targetPartition ?? targetPartition
                : targetPartition,
            failure: ScreenFirmwareUpdateFailure(
                description: error.localizedDescription,
                requiresReconciliation: true,
                diagnostic: String(reflecting: error)
            )
        )
    }
}
