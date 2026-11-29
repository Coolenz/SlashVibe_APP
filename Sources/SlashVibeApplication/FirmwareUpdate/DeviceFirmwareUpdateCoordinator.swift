import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Shared UI / CLI entry point. P4 keeps its existing activation implementation.
public actor DeviceFirmwareUpdateCoordinator: DeviceFirmwareWorkflowPort {
    public typealias BundledFirmwareSource = @Sendable (DeviceFirmwareTarget) throws -> (imageURL: URL, manifestURL: URL?, assetsURL: URL?)

    private let bundledFirmware: BundledFirmwareSource
    private let controller: any ControllerUSBSource
    private let screen: ScreenFirmwareUpdateCoordinator
    private let screenInspector: any ScreenFirmwareImageInspector
    private let assetsInspector: any ScreenUIAssetInspector
    private let micInspector: any MicFirmwareImageInspector
    private let provider: any MicFirmwareSessionStarter
    private let journal: any MicFirmwareActivationJournalStore
    private let stableDuration: Duration
    private let confirmationTimeout: @Sendable (DeviceFirmwareTarget) -> Duration
    private let confirmationPollInterval: Duration
    private var busy = false
    private var current = DeviceFirmwareUpdateSnapshot(target: .p4)
    private var subscribers: [UUID: AsyncStream<DeviceFirmwareUpdateSnapshot>.Continuation] = [:]

    public init(screen: ScreenFirmwareUpdateCoordinator,
                controller: any ControllerUSBSource,
                screenInspector: any ScreenFirmwareImageInspector,
                assetsInspector: any ScreenUIAssetInspector,
                micInspector: any MicFirmwareImageInspector,
                provider: any MicFirmwareSessionStarter,
                journal: any MicFirmwareActivationJournalStore,
                bundledFirmware: @escaping BundledFirmwareSource = { _ in
                    throw DeviceFirmwareUpdateError.invalidRequest("Bundled firmware source is not configured.")
                },
                stableDuration: Duration = .seconds(12),
                confirmationTimeout: @escaping @Sendable (DeviceFirmwareTarget) -> Duration = { $0 == .tx ? .seconds(90) : .seconds(45) },
                confirmationPollInterval: Duration = .milliseconds(500)) {
        self.bundledFirmware = bundledFirmware
        self.controller = controller
        self.screen = screen
        self.screenInspector = screenInspector
        self.assetsInspector = assetsInspector
        self.micInspector = micInspector
        self.provider = provider
        self.journal = journal
        self.stableDuration = stableDuration
        self.confirmationTimeout = confirmationTimeout
        self.confirmationPollInterval = confirmationPollInterval
    }

    public func snapshot() -> DeviceFirmwareUpdateSnapshot { current }

    /// Only ends the local failed task and keeps the original P4/RX/TX records; sends no BEGIN, END or restart.
    public func resetFailedUpdate() async throws {
        guard !busy else { throw DeviceFirmwareUpdateError.busy }
        busy = true
        defer { busy = false }
        do {
            try await screen.resetFailedUpdate()
            try await journal.archiveFailedUpdate()
            commit(.init(target: .p4))
        } catch {
            let pending: Bool
            do { pending = try await journal.load() != nil }
            catch { pending = true }
            let screenPending = await screen.snapshot().failure?.requiresReconciliation == true
            fail(error, unresolved: pending || screenPending)
            throw error
        }
    }

    public func makeSnapshotStream() -> AsyncStream<DeviceFirmwareUpdateSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }

    public func status(target: DeviceFirmwareTarget) async throws -> DeviceFirmwareUpdateSnapshot {
        if busy { return current }
        let pending = try await journal.load()
        if busy { return current }
        if let pending {
            var value = DeviceFirmwareUpdateSnapshot(target: pending.image.target, phase: .outcomeUnknown,
                operationID: pending.operationID, image: pending.image)
            value.failure = .init(description: DeviceFirmwareUpdateError.unresolvedActivation.localizedDescription,
                                  requiresReconciliation: true)
            commit(value)
        } else if target == .p4 {
            let snapshot = await screen.refreshActivationStatus()
            if busy { return current }
            var value = current.target == .p4 ? current : DeviceFirmwareUpdateSnapshot(target: .p4)
            applyScreen(snapshot, to: &value)
            commit(value)
        } else if current.target != target || current.phase == .outcomeUnknown {
            commit(.init(target: target))
        }
        return current
    }

    /// Product entry points use only the firmware shipped with this application version.
    public func preflight(target: DeviceFirmwareTarget) async throws -> DeviceFirmwareImageMetadata {
        guard !busy else { throw DeviceFirmwareUpdateError.busy }
        let files = try bundledFirmware(target)
        return try await preflight(target: target, imageURL: files.imageURL,
            manifestURL: files.manifestURL, assetsURL: files.assetsURL)
    }

    public func install(target: DeviceFirmwareTarget, workflowID: UUID? = nil) async throws -> DeviceFirmwareUpdateSnapshot {
        guard !busy else { throw DeviceFirmwareUpdateError.busy }
        let files = try bundledFirmware(target)
        return try await install(target: target, imageURL: files.imageURL,
            manifestURL: files.manifestURL, assetsURL: files.assetsURL, workflowID: workflowID)
    }

    public func preflight(target: DeviceFirmwareTarget, imageURL: URL, manifestURL: URL? = nil,
                          assetsURL: URL? = nil) async throws -> DeviceFirmwareImageMetadata {
        guard !busy else { throw DeviceFirmwareUpdateError.busy }
        try validatePaths(target: target, imageURL: imageURL, manifestURL: manifestURL, assetsURL: assetsURL)
        if target == .p4 {
            let image = try screenInspector.inspectImage(at: imageURL)
            let assets = try inspectScreenAssets(image: image, assetsURL: assetsURL)
            return Self.metadata(image.metadata, assetsByteCount: assets?.metadata.byteCount)
        }
        return try micInspector.inspect(target: target, imageURL: imageURL, manifestURL: manifestURL).metadata
    }

    public func bundledFirmwareMatches(_ observation: DeviceFirmwareUpdateSnapshot) throws -> Bool {
        let files = try bundledFirmware(observation.target)
        if observation.target == .p4 {
            let image = try screenInspector.inspectImage(at: files.imageURL)
            let assets = try inspectScreenAssets(image: image, assetsURL: files.assetsURL)
            guard let running = observation.inspection?.observation,
                  running.version == image.metadata.version,
                  image.metadata.elfSHA256 != nil, running.elfSHA256 == image.metadata.elfSHA256,
                  running.runningPartition == running.configuredPartition, running.health?.otaActive != true,
                  running.health?.state == "valid", running.health?.pendingVerify == false else { return false }
            return assets == nil || (running.uiAssets?.sha256 == assets?.metadata.sha256 && running.uiAssets?.verified == true && running.uiAssets?.ready == true)
        }
        let image = try micInspector.inspect(target: observation.target, imageURL: files.imageURL, manifestURL: files.manifestURL)
        return observation.observation?.isRunning == true && observation.observation?.revision == image.metadata.revision
    }

    public func inspect(target: DeviceFirmwareTarget, workflowID: UUID? = nil) async throws -> DeviceFirmwareUpdateSnapshot {
        try reserve(target)
        defer { busy = false }
        do {
            var result = current
            if target == .p4 { result.inspection = try await screen.inspectCurrentDevice(workflowID: workflowID) }
            else {
                result.observation = try await screen.withPeripheralMaintenance(workflowID: workflowID) { [self] in
                    let session = try await provider.acquire(target: target)
                    do { let value = try await session.query(); await session.release(); return value }
                    catch { await session.release(); throw error }
                }
            }
            result.phase = .idle
            commit(result)
            // Inspection alone never resolves or hides an unresolved END.
            if let pending = try await journal.load() {
                var pendingState = current
                pendingState.phase = .outcomeUnknown
                pendingState.failure = .init(description: "Pending \(pending.image.target.rawValue) activation requires reconcile.", requiresReconciliation: true)
                commit(pendingState)
            }
            return current
        } catch { fail(error, unresolved: false); throw error }
    }

    public func install(target: DeviceFirmwareTarget, imageURL: URL, manifestURL: URL? = nil,
                        assetsURL: URL? = nil, workflowID: UUID? = nil) async throws -> DeviceFirmwareUpdateSnapshot {
        try Task.checkCancellation()
        try reserve(target)
        defer { busy = false }
        do {
            try validatePaths(target: target, imageURL: imageURL, manifestURL: manifestURL, assetsURL: assetsURL)
            guard try await journal.load() == nil else { throw DeviceFirmwareUpdateError.unresolvedActivation }
            if target == .p4 {
                let image = try screenInspector.inspectImage(at: imageURL)
                let assets = try inspectScreenAssets(image: image, assetsURL: assetsURL)
                var value = current
                value.image = Self.metadata(image.metadata, assetsByteCount: assets?.metadata.byteCount)
                commit(value)
                let operationID = current.operationID
                let stream = await screen.makeSnapshotStream()
                let progress = Task { [weak self] in
                    for await snapshot in stream {
                        guard !Task.isCancelled else { break }
                        await self?.forwardScreen(snapshot, operationID: operationID)
                    }
                }
                defer { progress.cancel() }
                let result = try await screen.installAndActivate(image: image, assets: assets, workflowID: workflowID)
                value = current
                value.screen = await screen.snapshot()
                value.inspection = .init(observation: result.confirmation.observation, deviceIdentity: nil, endpointStatus: nil)
                value.phase = .succeeded
                value.failure = nil
                commit(value)
            } else {
                let artifact = try micInspector.inspect(target: target, imageURL: imageURL, manifestURL: manifestURL)
                try await screen.withPeripheralMaintenance(workflowID: workflowID) { [self] in try await installMic(artifact) }
            }
            return current
        } catch {
            let unresolved: Bool
            do { unresolved = try await journal.load() != nil }
            catch { unresolved = true }
            let p4 = target == .p4 ? await screen.snapshot() : nil
            // The inner transfer may also have failed to query/abort recovery.
            // Preserve that evidence while upgrading the durable-journal blocking state.
            fail(error, unresolved: unresolved || p4?.failure?.requiresReconciliation == true,
                 description: current.failure?.description)
            throw error
        }
    }

    public func reconcile(target: DeviceFirmwareTarget) async throws -> DeviceFirmwareUpdateSnapshot {
        try reserve(target)
        defer { busy = false }
        do {
            if target == .p4 {
                let confirmation = try await screen.reconcileCurrentDevice()
                var value = current
                value.screen = await screen.snapshot()
                value.inspection = .init(observation: confirmation.observation, deviceIdentity: nil, endpointStatus: nil)
                value.phase = .succeeded
                commit(value)
            } else {
                try await screen.withPeripheralMaintenance { [self] in
                    try await reconcileMic(target: target)
                }
            }
            return current
        } catch {
            let unresolved: Bool
            if target == .p4 {
                // An activation error with an undecided conclusion leaves no blocked marker in the screen snapshot, so it must be judged undecided by the error itself.
                let pendingByError = (error as? ScreenFirmwareActivationError)?.outcomeStillPending == true
                let pendingBySnapshot = await screen.snapshot().failure?.requiresReconciliation == true
                unresolved = pendingByError || pendingBySnapshot
            } else {
                do { unresolved = try await journal.load() != nil }
                catch { unresolved = true }
            }
            fail(error, unresolved: unresolved)
            throw error
        }
    }

    private func reconcileMic(target: DeviceFirmwareTarget) async throws {
        guard let record = try await journal.load(), record.image.target == target else {
            throw DeviceFirmwareUpdateError.invalidRequest("No pending activation for this target.")
        }
        commit(.init(target: target, phase: .confirming, operationID: record.operationID, image: record.image))
        let session = try await provider.acquire(target: target)
        do {
            try await verify(session, record: record)
            await session.release()
        } catch { await session.release(); throw error }
    }

    private func installMic(_ image: MicFirmwareArtifact) async throws {
        // TX is written via the P4's USB Host and must be present first; RX goes over the P4 UART and does not depend on whether the controller is plugged in.
        if image.metadata.target == .tx {
            guard try await controller.checkControllerUSB().isReady else { throw ControllerUSBCheckError.notConnected }
        }
        let session = try await provider.acquire(target: image.metadata.target)
        var endIntent = false
        var beginAttempted = false
        do {
            // Whether the version should be flashed is decided by the workflow; here we only confirm the receiver is idle and not in the middle of a previous OTA.
            let before = try await session.query()
            guard before.isRunning else {
                throw DeviceFirmwareUpdateError.invalidRequest(
                    "\(image.metadata.target.rawValue.uppercased()) is not idle (state=\(before.state), detail=\(before.detail)).")
            }
            var value = current
            value.image = image.metadata
            value.progress = .init(completedByteCount: 0, totalByteCount: image.contents.count)
            commit(value)
            beginAttempted = true
            let begin = try await session.begin(image: image)
            try require(begin, state: 2, offset: 0)
            var offset = 0
            while offset < image.contents.count {
                let end = min(offset + 192, image.contents.count)
                let observation = try await session.writeChunk(offset: offset, data: image.contents.subdata(in: offset..<end))
                try require(observation, state: 3, offset: end)
                offset = end
                value = current
                value.phase = .transferring
                value.progress = .init(completedByteCount: offset, totalByteCount: image.contents.count)
                value.observation = observation
                commit(value)
            }
            let record = MicFirmwareActivationRecord(operationID: current.operationID!, image: image.metadata)
            // Any ambiguous journal write leaves the record in place and sends no END.
            try await journal.reserve(record)
            endIntent = true
            value = current
            value.phase = .confirming
            commit(value)
            do { _ = try await session.end() }
            catch let error as MicFirmwareTransportError {
                switch error {
                case .timeout, .unavailable, .deviceRejected: break // END may have committed; observe, never replay.
                default: throw error
                }
            }
            try await verify(session, record: record)
            await session.release()
        } catch {
            var failure = error.localizedDescription
            if beginAttempted && !endIntent {
                // Only an observed pre-commit receiver state permits a single ABORT.
                do {
                    let observation = try await session.query()
                    if [1, 2, 3].contains(observation.state) { _ = try await session.abort() }
                } catch { failure += " Recovery query/abort failed: \(error.localizedDescription)" }
            }
            await session.release()
            fail(error, unresolved: endIntent, description: failure)
            throw error
        }
    }

    private func verify(_ session: any MicFirmwareSession, record: MicFirmwareActivationRecord) async throws {
        let deadline = ContinuousClock.now.advanced(by: confirmationTimeout(record.image.target))
        var stableSince: ContinuousClock.Instant?
        while ContinuousClock.now < deadline {
            do {
                let observation = try await session.query()
                if observation.state >= 0x80 || observation.detail != 0 {
                    throw MicFirmwareTransportError.deviceRejected("state=\(observation.state), detail=\(observation.detail)")
                }
                var value = current
                value.observation = observation
                commit(value)
                if observation.isRunning && observation.revision == record.image.revision {
                    if stableSince == nil { stableSince = .now }
                    if stableSince!.duration(to: .now) >= stableDuration {
                        try await journal.resolve(operationID: record.operationID)
                        value.phase = .succeeded
                        value.failure = nil
                        commit(value)
                        return
                    }
                } else { stableSince = nil }
            } catch let error as MicFirmwareTransportError {
                switch error {
                case .timeout, .unavailable, .deviceRejected:
                    // Match the proven sender: QUERY can be rejected while the peripheral
                    // reboots. Only stable idle + target revision can resolve the journal.
                    stableSince = nil
                default: throw error
                }
            }
            try await Task.sleep(for: confirmationPollInterval)
        }
        throw DeviceFirmwareUpdateError.installationUnverified
    }

    private func require(_ value: MicFirmwareObservation, state: UInt8, offset: Int) throws {
        guard value.state == state, value.detail == 0, value.nextOffset == offset, value.maximumChunkSize == 192 else {
            throw MicFirmwareTransportError.unexpectedResponse("expected state \(state), next \(offset); got \(value)")
        }
    }

    private func reserve(_ target: DeviceFirmwareTarget) throws {
        guard !busy else { throw DeviceFirmwareUpdateError.busy }
        busy = true
        commit(.init(target: target, phase: .preparing, operationID: UUID()))
    }

    private func inspectScreenAssets(image: ScreenFirmwareImageArtifact, assetsURL: URL?) throws -> ScreenUIAssetArtifact? {
        guard let assetsURL else { return nil }
        guard image.metadata.projectName == "lvgl_demo_v9", image.metadata.byteCount <= 0x300000,
              image.metadata.elfSHA256?.count == 64 else {
            throw ScreenUIAssetError.invalidArtifact("bundle requires a Screen App image")
        }
        return try assetsInspector.inspectAssets(at: assetsURL)
    }

    private func validatePaths(target: DeviceFirmwareTarget, imageURL: URL, manifestURL: URL?, assetsURL: URL?) throws {
        guard imageURL.isFileURL, imageURL.path.hasPrefix("/"),
              target == .p4 ? manifestURL == nil : assetsURL == nil else {
            throw DeviceFirmwareUpdateError.invalidRequest("P4 accepts assets; TX/RX accept a manifest. Use absolute file paths.")
        }
    }

    private func fail(_ error: any Error, unresolved: Bool, description: String? = nil) {
        var value = current
        value.phase = unresolved ? .outcomeUnknown : .failed
        value.failure = .init(description: description ?? error.localizedDescription,
                               requiresReconciliation: unresolved,
                               diagnostic: String(reflecting: error))
        commit(value)
    }

    private func commit(_ value: DeviceFirmwareUpdateSnapshot) {
        guard current != value else { return }
        current = value
        for subscriber in subscribers.values { subscriber.yield(value) }
    }

    private func removeSubscriber(_ id: UUID) { subscribers[id] = nil }

    private func forwardScreen(_ snapshot: ScreenFirmwareUpdateSnapshot, operationID: UUID?) {
        guard busy, current.operationID == operationID, current.target == .p4,
              current.phase != .succeeded else { return }
        var value = current
        applyScreen(snapshot, to: &value)
        commit(value)
    }

    private func applyScreen(_ snapshot: ScreenFirmwareUpdateSnapshot, to value: inout DeviceFirmwareUpdateSnapshot) {
        value.screen = snapshot
        value.progress = snapshot.progress
        value.failure = snapshot.failure
        switch snapshot.phase {
        case .idle:
            if value.phase != .succeeded && !busy { value.phase = .idle }
        case .preparing: value.phase = .preparing
        case .transferring: value.phase = .transferring
        case .awaitingReconciliation: value.phase = .confirming
        case .outcomeUnknown: value.phase = .outcomeUnknown
        case .failed: value.phase = .failed
        }
    }

    private static func metadata(_ image: ScreenFirmwareImageMetadata,
                                 assetsByteCount: Int? = nil) -> DeviceFirmwareImageMetadata {
        .init(target: .p4, productID: image.projectName, version: image.version,
              byteCount: image.byteCount, sha256: image.sha256, assetsByteCount: assetsByteCount)
    }
}
