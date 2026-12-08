import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

// MARK: - Two stubs (shape aligned with the existing stubs of DeviceFirmwareWorkflowCoordinatorTests)

actor FlowEngineDouble: DeviceFirmwareWorkflowPort, ControllerUSBSource, DeviceFirmwareWorkflowPresentationPort {
    private(set) var installed: [DeviceFirmwareTarget] = []
    /// The package images the workflow handed over, in install order.
    private(set) var installedFiles: [URL] = []
    private var running: [String: Int] = ["p4": 1, "tx": 1, "rx": 1]
    private var current = DeviceFirmwareUpdateSnapshot(target: .p4)
    private var controllerReady = true
    private var nextPreflightError: DeviceFirmwareUpdateError?
    private var inspectErrors: [DeviceFirmwareTarget: any Error] = [:]
    private var completionDisplayError: DeviceFirmwareDisplayError?
    private(set) var completionDisplayAttempts = 0

    func setControllerReady(_ ready: Bool) { controllerReady = ready }
    func failNextPreflight(with error: DeviceFirmwareUpdateError) { nextPreflightError = error }
    func failInspect(_ target: DeviceFirmwareTarget, with error: any Error) { inspectErrors[target] = error }
    func failCompletionDisplay(with error: DeviceFirmwareDisplayError) { completionDisplayError = error }

    func snapshot() -> DeviceFirmwareUpdateSnapshot { current }
    func status(target: DeviceFirmwareTarget) -> DeviceFirmwareUpdateSnapshot { current }
    func makeSnapshotStream() -> AsyncStream<DeviceFirmwareUpdateSnapshot> { AsyncStream { $0.finish() } }
    func preflight(target: DeviceFirmwareTarget, files: StagedDeviceFirmwareFiles) throws -> DeviceFirmwareImageMetadata {
        if let error = nextPreflightError {
            nextPreflightError = nil
            throw error
        }
        return .init(target: target, productID: target.rawValue, version: "2.0.0",
                     revision: 0x02000000, byteCount: 1, sha256: "test")
    }
    func inspect(target: DeviceFirmwareTarget, workflowID: UUID?) throws -> DeviceFirmwareUpdateSnapshot {
        if let error = inspectErrors[target] { throw error }
        var value = DeviceFirmwareUpdateSnapshot(target: target)
        let major = running[target.rawValue]!
        if target == .p4 {
            value.inspection = .init(observation: .init(bindingGeneration: .init(rawValue: 4),
                applicationName: "screen", version: "\(major).0.0", runningPartition: "ota_1",
                configuredPartition: "ota_1", health: .init(state: "valid", pendingVerify: false)),
                deviceIdentity: nil, endpointStatus: .ready)
        } else {
            value.observation = .init(state: 0, detail: 0, nextOffset: 0, maximumChunkSize: 192,
                                      revision: UInt32(major) << 24)
        }
        return value
    }
    func install(target: DeviceFirmwareTarget, files: StagedDeviceFirmwareFiles, workflowID: UUID?) throws -> DeviceFirmwareUpdateSnapshot {
        installed.append(target)
        installedFiles.append(files.imageURL)
        running[target.rawValue] = 2
        current = .init(target: target, phase: .succeeded)
        return current
    }
    func reconcile(target: DeviceFirmwareTarget) throws -> DeviceFirmwareUpdateSnapshot { current }
    func checkControllerUSB() -> ControllerUSBObservation { .init(connected: controllerReady, protocolReady: controllerReady) }
    func presentFirmwareWorkflow(_ state: DeviceFirmwareDisplayState) throws {
        guard state.phase == .succeeded else { return }
        completionDisplayAttempts += 1
        if let completionDisplayError { throw completionDisplayError }
    }
}

private struct FlowScreenDouble: ScreenFirmwareTransferPort, ScreenFirmwareDeviceInspector, ScreenFirmwareActivationJournalStore {
    func prepare(image: ScreenFirmwareImageArtifact, progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void) async throws -> ScreenFirmwarePreparedTransfer {
        throw DeviceFirmwareUpdateError.invalidRequest("unused")
    }
    func sendActivationEnd() async throws {}
    func release() async {}
    func queryRunningFirmwareVersion() async throws -> String { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        throw ScreenFirmwareDeviceInspectionError.deviceNotReady
    }
    func load() async throws -> ScreenFirmwareActivationRecord? { nil }
    func reserve(_ record: ScreenFirmwareActivationRecord) async throws -> ScreenFirmwareActivationReservation { .reserved }
    func resolve(operationID: UUID) async throws -> Bool { true }
}

actor StubStager: RemoteDeviceFirmwareStagingPort {
    var files: [DeviceFirmwareTarget: StagedDeviceFirmwareFiles] = [:]
    var failure: (any Error)?
    private(set) var stagedCalls: [DeviceUpdatePlannedTargets] = []

    func setFiles(_ files: [DeviceFirmwareTarget: StagedDeviceFirmwareFiles], failure: (any Error)? = nil) {
        self.files = files
        self.failure = failure
    }

    func stage(targets: DeviceUpdatePlannedTargets,
               manifestSource: any UpdateManifestSource,
               appVersion: String, channel: UpdateChannel,
               progress: (@Sendable (Int64) -> Void)?) async throws
        -> [DeviceFirmwareTarget: StagedDeviceFirmwareFiles] {
        stagedCalls.append(targets)
        if let failure { throw failure }
        progress?(targets.totalPackageBytes)
        return files
    }
}

actor StubFlowManifestSource: UpdateManifestSource {
    var result: Result<UpdateManifest, any Error>

    init(result: Result<UpdateManifest, any Error>) {
        self.result = result
    }

    func setResult(_ newValue: Result<UpdateManifest, any Error>) {
        result = newValue
    }

    func fetchManifest(appVersion: String, channel: UpdateChannel) async throws -> UpdateManifest {
        switch result {
        case .success(let manifest): return manifest
        case .failure(let error): throw error
        }
    }
}

actor ProbeDouble {
    private(set) var calls = 0
    private var probes: DeviceFirmwareProbes
    private var error: (any Error)?

    init(probes: DeviceFirmwareProbes = .screenOffline) {
        self.probes = probes
    }

    func set(_ probes: DeviceFirmwareProbes) { self.probes = probes; error = nil }
    func fail(with error: any Error) { self.error = error }

    nonisolated func closure() -> @Sendable () async throws -> DeviceFirmwareProbes {
        { try await self.probe() }
    }

    private func probe() throws -> DeviceFirmwareProbes {
        calls += 1
        if let error { throw error }
        return probes
    }
}

/// Record stub whose shape matches the real readout: after recordInstalledVersions writes, recordedVersions can read it back.
actor RecordedDouble {
    private var versions: DeviceFirmwareReportedVersions
    private(set) var recordedPlans: [DeviceUpdatePlannedTargets] = []

    init(initial: DeviceFirmwareReportedVersions) {
        self.versions = initial
    }

    nonisolated func recordedClosure() -> @Sendable () async -> DeviceFirmwareReportedVersions {
        { await self.versions }
    }

    nonisolated func recordClosure() -> @Sendable (DeviceUpdatePlannedTargets) async -> Void {
        { targets in await self.record(targets) }
    }

    private func record(_ targets: DeviceUpdatePlannedTargets) {
        recordedPlans.append(targets)
        versions = DeviceFirmwareReportedVersions(
            p4: targets.p4.map(\.version) ?? versions.p4,
            tx: targets.tx.map(\.version) ?? versions.tx,
            rx: targets.rx.map(\.version) ?? versions.rx)
    }
}

// MARK: - Suite

@Suite(.serialized)
struct DeviceFirmwareRemoteUpdateFlowTests {
    private func p4Target(
        version: String, layoutSHA256: String? = ScreenFirmwareLayout.sha256,
        assets: UpdatePackageReference? = nil
    ) -> P4FirmwareReleaseTarget {
        P4FirmwareReleaseTarget(version: P4FirmwareVersion(string: version)!,
                                url: URL(string: "https://download.slashvibe.ai/firmware/p4/p4.bin")!,
                                sha256: String(repeating: "a", count: 64), sizeBytes: 10,
                                assets: assets, requiresTxVersion: nil, layoutSHA256: layoutSHA256)
    }

    private func txTarget(version: String) -> TXFirmwareReleaseTarget {
        TXFirmwareReleaseTarget(version: TXFirmwareVersion(string: version)!,
                                url: URL(string: "https://download.slashvibe.ai/firmware/tx/tx.bin")!,
                                sha256: String(repeating: "a", count: 64), sizeBytes: 10)
    }

    private func manifestWithP4(_ version: String) -> UpdateManifest {
        manifest(with: DeviceFirmwareReleaseSet(
            id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n",
            p4: p4Target(version: version), tx: nil, rx: nil))
    }

    private func manifest(with set: DeviceFirmwareReleaseSet) -> UpdateManifest {
        UpdateManifest(app: nil, deviceSets: [set])
    }

    private let screenOnline = DeviceFirmwareProbes(
        p4: .connected(P4FirmwareVersion(string: "0.3.55")),
        tx: .connected(TXFirmwareVersion(string: "1.1.0.100")),
        rx: .connected(RXFirmwareVersion(string: "1.0.0.37")))

    private func make(
        manifestResult: Result<UpdateManifest, any Error>,
        recorded: DeviceFirmwareReportedVersions = DeviceFirmwareReportedVersions(
            p4: P4FirmwareVersion(string: "0.3.55"), tx: nil, rx: nil),
        probes: DeviceFirmwareProbes? = nil,
        isVoiceBusy: Bool = false,
        stagerOverride: (any RemoteDeviceFirmwareStagingPort)? = nil
    ) -> (flow: DeviceFirmwareRemoteUpdateFlow, engine: FlowEngineDouble, stager: StubStager,
          registry: UpdateActivityRegistry, source: StubFlowManifestSource,
          probe: ProbeDouble, recorded: RecordedDouble, workflow: DeviceFirmwareWorkflowCoordinator) {
        let engine = FlowEngineDouble()
        let screen = ScreenFirmwareUpdateCoordinator(
            transfer: FlowScreenDouble(), deviceInspector: FlowScreenDouble(),
            activationJournal: FlowScreenDouble())
        let workflow = DeviceFirmwareWorkflowCoordinator(
            device: engine, screen: screen, controller: engine, display: engine,
            controllerSettleTimeout: .milliseconds(80), controllerPollInterval: .milliseconds(10))
        let stager = StubStager()
        let staging: any RemoteDeviceFirmwareStagingPort = stagerOverride ?? stager
        let registry = UpdateActivityRegistry(isVoiceBusy: { isVoiceBusy })
        let source = StubFlowManifestSource(result: manifestResult)
        let probe = ProbeDouble(probes: probes ?? screenOnline)
        let recordedStore = RecordedDouble(initial: recorded)
        let flow = DeviceFirmwareRemoteUpdateFlow(
            manifestSource: source,
            recordedVersions: recordedStore.recordedClosure(),
            probeLive: probe.closure(),
            recordInstalledVersions: recordedStore.recordClosure(),
            stager: staging,
            workflow: workflow,
            registry: registry,
            appVersion: { "0.3.6" },
            channel: .prod)
        return (flow, engine, stager, registry, source, probe, recordedStore, workflow)
    }

    // MARK: Background verdict (manifest × local records, without touching the device)

    /// The background ruling looks only at the manifest + local records and does not touch the device: all four conclusions come from the same entry.
    @Test(arguments: [
        "plansUpdateFromRecord", "upToDateWhenRecordCurrent",
        "manifestFailureIsUnavailable", "requiresAppUpdate",
    ])
    func refreshAdjudicatesFromRecordWithoutProbing(scenario: String) async throws {
        let manifestResult: Result<UpdateManifest, any Error>
        switch scenario {
        case "plansUpdateFromRecord":
            manifestResult = .success(manifestWithP4("0.3.60"))
        case "upToDateWhenRecordCurrent":
            manifestResult = .success(manifestWithP4("0.3.55"))
        case "manifestFailureIsUnavailable":
            manifestResult = .failure(UpdateManifestError.offline)
        default:
            manifestResult = .success(manifest(with: DeviceFirmwareReleaseSet(
                id: "s1", minAppVersion: "0.4.0", notesZh: "n", notesEn: "n",
                p4: p4Target(version: "0.3.60"), tx: nil, rx: nil)))
        }
        let made = make(manifestResult: manifestResult)
        await made.flow.refresh()
        let snapshot = await made.flow.snapshot()
        switch scenario {
        case "plansUpdateFromRecord":
            guard case .update(let setID, let targets) = snapshot.status else {
                Issue.record("expected update, got \(snapshot.status)")
                return
            }
            #expect(setID == "s1")
            #expect(targets == [.p4])
        case "upToDateWhenRecordCurrent":
            #expect(snapshot.status == .upToDate)
        case "manifestFailureIsUnavailable":
            #expect(snapshot.status == .manifestUnavailable)
        default:
            #expect(snapshot.status == .requiresAppUpdate(minAppVersion: "0.4.0"))
        }
        #expect(await made.probe.calls == 0)
    }

    // MARK: Page check (connection snapshot)

    @Test
    func refreshLiveProbesAndAdjudicatesWithReportedVersions() async throws {
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")))
        let outcome = await made.flow.refreshLive()
        #expect(outcome == .adjudicated)
        #expect(await made.probe.calls == 1)
        var snapshot = await made.flow.snapshot()
        #expect(snapshot.probes == screenOnline)
        guard case .update(let setID, _) = snapshot.status else {
            Issue.record("expected update after live check")
            return
        }
        #expect(setID == "s1")
        // Installable = owed ∩ connected
        #expect(snapshot.installableTargets == [.p4])
    }

    /// Screen offline: still decided by records (owed items and reminders do not vanish because of being offline), and the snapshot carries the probes needed for the whole-page not-connected state.
    @Test
    func refreshLiveScreenOfflineKeepsDebtAdjudication() async throws {
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")), probes: .screenOffline)
        let outcome = await made.flow.refreshLive()
        #expect(outcome == .adjudicated)
        let snapshot = await made.flow.snapshot()
        guard case .update = snapshot.status else {
            Issue.record("expected update even while screen offline")
            return
        }
        #expect(snapshot.probes == .screenOffline)
        #expect(snapshot.installableTargets.isEmpty)
    }
    // MARK: Staging + start

    /// No executable plan / no indebted endpoint connected: one-click does not start in either case, and the error code tells the reasons apart.
    @Test
    func stageAndStartWithoutAnApplicablePlanThrows() async throws {
        let noPlan = make(manifestResult: .success(manifestWithP4("0.3.60")))
        do {
            try await noPlan.flow.stageAndStart()
            Issue.record("expected noApplicablePlan")
        } catch let error as DeviceFirmwareRemoteUpdateFlowError {
            #expect(error == .noApplicablePlan)
        }

        // There is debt but none of the indebted endpoints is connected right now: one-click does not start, and the debt is left for the next reminder.
        let disconnected = make(manifestResult: .success(manifestWithP4("0.3.60")), probes: .screenOffline)
        await disconnected.flow.refreshLive()
        do {
            try await disconnected.flow.stageAndStart()
            Issue.record("expected noConnectedTarget")
        } catch let error as DeviceFirmwareRemoteUpdateFlowError {
            #expect(error == .noConnectedTarget)
        }
        #expect(await disconnected.engine.installed.isEmpty)
    }

    /// The workflow installs exactly the packages the stager handed over; afterwards the flow releases the mutual exclusion.
    @Test
    func stageAndStartRunsWorkflowWithTheStagedPackages() async throws {
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")))
        await made.stager.setFiles([.p4: StagedDeviceFirmwareFiles(
            imageURL: URL(fileURLWithPath: "/tmp/remote/p4.bin"),
            manifestURL: nil, totalBytes: 10)])
        await made.flow.refreshLive()

        try await made.flow.stageAndStart()

        let snapshot = await made.flow.snapshot()
        // After install the record is written back and re-decided by record: the page lands directly on "Up to date".
        #expect(snapshot.status == .upToDate)
        #expect(snapshot.plan == nil)
        let installed = await made.engine.installed
        #expect(installed == [.p4])
        #expect(await made.engine.installedFiles.map(\.lastPathComponent) == ["p4.bin"])
        // Mutual exclusion released
        #expect(await made.registry.activeKinds().isEmpty)
    }

    @Test(.bug(id: "firmware-completion-screen-failure-masks-install",
               "A failed completion display must leave a verified install recorded as successful."))
    func completionDisplayFailurePreservesTheInstalledVersion() async throws {
        let version = try #require(P4FirmwareVersion(string: "0.3.60"))
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")))
        await made.stager.setFiles([.p4: .init(
            imageURL: URL(fileURLWithPath: "/tmp/remote/p4.bin"), manifestURL: nil, totalBytes: 10)])
        await made.engine.failCompletionDisplay(with: .transport("Completion notification timed out"))
        await made.flow.refreshLive()

        try await finishInstall(made.flow)

        let completed = await made.workflow.snapshot()
        #expect(completed.phase == .succeeded)
        #expect(completed.failure == nil)
        #expect(await made.engine.installed == [.p4])
        #expect(await made.engine.completionDisplayAttempts == 1)
        #expect(await made.recorded.recordedPlans.map { $0.p4?.version } == [version])
        #expect(await made.flow.snapshot().status == .upToDate)
        #expect(await made.registry.activeKinds().isEmpty)
    }

    @Test(.bug(id: "remote-firmware-fast-failure-holds-update-lock",
               "A workflow that fails before writing must release update activity and permit a fresh attempt."))
    func failedPreflightReleasesUpdateActivityAndAllowsAnotherInstall() async throws {
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")))
        await made.stager.setFiles([.p4: .init(
            imageURL: URL(fileURLWithPath: "/tmp/remote/p4.bin"), manifestURL: nil, totalBytes: 10)])
        await made.engine.failNextPreflight(with: .invalidRequest("Image unavailable"))
        await made.flow.refreshLive()

        try await finishInstall(made.flow)

        let failed = await made.workflow.snapshot()
        #expect(failed.phase == .failed)
        #expect(await made.engine.installed.isEmpty)
        #expect(await made.recorded.recordedPlans.isEmpty)
        #expect(await made.registry.activeKinds().isEmpty)

        try await finishInstall(made.flow)

        let retried = await made.workflow.snapshot()
        #expect(retried.phase == .succeeded)
        #expect(retried.operationID != failed.operationID)
        #expect(await made.engine.installed == [.p4])
        #expect(await made.recorded.recordedPlans.count == 1)
        #expect(await made.flow.snapshot().status == .upToDate)
        #expect(await made.registry.activeKinds().isEmpty)
    }

    private func finishInstall(_ flow: DeviceFirmwareRemoteUpdateFlow) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await flow.stageAndStart() }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw FirmwareInstallDeadlineExceeded()
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }

    /// Skipped endpoints do not write back records: the owed items are kept, wrap-up re-decision continues with update, and the reminder persists.
    @Test
    func skippedTargetKeepsDebtAfterPartialInstall() async throws {
        let set = DeviceFirmwareReleaseSet(
            id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n",
            p4: p4Target(version: "0.3.60"), tx: txTarget(version: "1.1.0.110"), rx: nil)
        let made = make(manifestResult: .success(manifest(with: set)))
        // TX is online at check time and drops offline at install time (controller not ready within the settle window → skipped as not connected).
        await made.engine.setControllerReady(false)
        await made.flow.refreshLive()
        await made.stager.setFiles([
            .p4: StagedDeviceFirmwareFiles(
                imageURL: URL(fileURLWithPath: "/tmp/remote/p4.bin"),
                manifestURL: nil, totalBytes: 10),
            .tx: StagedDeviceFirmwareFiles(
                imageURL: URL(fileURLWithPath: "/tmp/remote/tx.bin"),
                manifestURL: URL(fileURLWithPath: "/tmp/remote/tx.json"), totalBytes: 10),
        ])
        try await made.flow.stageAndStart()

        let snapshot = await made.flow.snapshot()
        #expect(await made.engine.installed == [.p4])
        guard case .update(_, let targets) = snapshot.status else {
            Issue.record("expected remaining tx debt, got \(snapshot.status)")
            return
        }
        #expect(targets == [.tx])
        // Only write back the P4 that was actually installed
        let plans = await made.recorded.recordedPlans
        #expect(plans.count == 1)
        #expect(plans.first?.p4 != nil)
        #expect(plans.first?.tx == nil)
    }

    @Test(.bug(id: "incompatible-screen-release-blocks-peripheral-updates",
               "A Screen manifest for an unsupported layout prevented independent TX and RX updates."),
          arguments: [(nil as String?, false), (String(repeating: "b", count: 64), false),
                      (ScreenFirmwareLayout.sha256, true)])
    func incompatibleScreenReleaseLeavesCompatiblePeripheralUpdatesAvailable(
        layoutSHA256: String?, hasLegacyAssets: Bool
    ) async throws {
        let assets = hasLegacyAssets ? txTarget(version: "1.1.0.110").package : nil
        let set = DeviceFirmwareReleaseSet(
            id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n",
            p4: p4Target(version: "0.3.60", layoutSHA256: layoutSHA256, assets: assets),
            tx: txTarget(version: "1.1.0.110"),
            rx: RXFirmwareReleaseTarget(version: RXFirmwareVersion(string: "1.0.0.38")!,
                url: URL(string: "https://download.slashvibe.ai/firmware/rx/rx.bin")!,
                sha256: String(repeating: "c", count: 64), sizeBytes: 10, requiresTxVersion: nil))
        let made = make(manifestResult: .success(manifest(with: set)))
        await made.stager.setFiles([
            .tx: .init(imageURL: URL(fileURLWithPath: "/tmp/remote/tx.bin"), manifestURL: nil, totalBytes: 10),
            .rx: .init(imageURL: URL(fileURLWithPath: "/tmp/remote/rx.bin"), manifestURL: nil, totalBytes: 10),
        ])
        await made.flow.refreshLive()
        let ready = await made.flow.snapshot()
        #expect(ready.installableTargets == [.tx, .rx])
        #expect(ready.screenReleaseIssue == ScreenFirmwareLayoutError.incompatibleRemoteManifest.localizedDescription)

        try await made.flow.stageAndStart()

        #expect(await made.engine.installed == [.tx, .rx])
        let afterInstall = await made.flow.snapshot()
        #expect(afterInstall.status == .failed(description: ScreenFirmwareLayoutError.incompatibleRemoteManifest.localizedDescription,
                                              retryable: false))
    }

    @Test(.bug(id: "screen-release-layout-failure-retries-stale-plan",
               "Re-check must replace an invalid Screen manifest before any download can start."))
    func invalidScreenOnlyReleaseRequiresRecheckBeforeStaging() async throws {
        let invalid = DeviceFirmwareReleaseSet(
            id: "s1", minAppVersion: nil, notesZh: "n", notesEn: "n",
            p4: p4Target(version: "0.3.60", layoutSHA256: nil), tx: nil, rx: nil)
        let made = make(manifestResult: .success(manifest(with: invalid)))
        await made.flow.refreshLive()
        let rejected = await made.flow.snapshot()
        #expect(rejected.status == .failed(description: ScreenFirmwareLayoutError.incompatibleRemoteManifest.localizedDescription,
                                           retryable: false))
        await #expect(throws: DeviceFirmwareRemoteUpdateFlowError.noApplicablePlan) {
            try await made.flow.stageAndStart()
        }
        #expect(await made.stager.stagedCalls.isEmpty)

        await made.source.setResult(.success(manifestWithP4("0.3.60")))
        await made.flow.refreshLive()
        let corrected = await made.flow.snapshot()
        #expect(corrected.status == .update(setID: "s1", targets: [.p4]))
        #expect(corrected.installableTargets == [.p4])
        #expect(corrected.screenReleaseIssue == nil)
    }

    @Test
    func stageFailureReleasesMutexAndAllowsRetry() async throws {
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")))
        await made.stager.setFiles([:], failure: URLError(.timedOut))
        await made.flow.refreshLive()
        do {
            try await made.flow.stageAndStart()
            Issue.record("expected staging failure")
        } catch is URLError {
        }
        let snapshot = await made.flow.snapshot()
        guard case .failed(_, let retryable) = snapshot.status else {
            Issue.record("expected failed, got \(snapshot.status)")
            return
        }
        #expect(retryable)
        #expect(await made.registry.activeKinds().isEmpty)
        #expect(await made.engine.installed.isEmpty)

        // The same ruled plan can be retried (the withdraw-window re-check lives in the downloader).
        await made.stager.setFiles([.p4: StagedDeviceFirmwareFiles(
            imageURL: URL(fileURLWithPath: "/tmp/remote/p4.bin"),
            manifestURL: nil, totalBytes: 10)])
        try await made.flow.stageAndStart()
        #expect(await made.engine.installed == [.p4])
    }

    /// A rejected withdrawal-window re-check (including the 4xx mid-deployment state) counts as not getting a normal server conclusion, and is always retryable.
    @Test(arguments: [503, 404, 403])
    func stagingManifestErrorClassification(statusCode: Int) async throws {
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")))
        await made.stager.setFiles([:], failure: UpdateManifestError.serverRejected(statusCode))
        await made.flow.refreshLive()
        do {
            try await made.flow.stageAndStart()
            Issue.record("expected staging failure")
        } catch is UpdateManifestError {
        }
        let snapshot = await made.flow.snapshot()
        guard case .failed(_, let retryable) = snapshot.status else {
            Issue.record("expected failed, got \(snapshot.status)")
            return
        }
        #expect(retryable == true)
    }

    @Test
    func softwareUpdateHoldingMutexBlocksStaging() async throws {
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")))
        await made.flow.refreshLive()
        try await made.registry.begin(.softwareUpdate)
        do {
            try await made.flow.stageAndStart()
            Issue.record("expected busy conflict")
        } catch let error as UpdateActivityConflictError {
            #expect(error == .busy(with: .softwareUpdate))
        }
        #expect(await made.registry.activeKinds() == [.softwareUpdate])
        await made.registry.end(.softwareUpdate)
    }

    /// refresh during staging does not overwrite the verdict: otherwise staging would be torn into an old conclusion.
    @Test
    func refreshDoesNotOverwriteInFlightStaging() async throws {
        let blocker = StagingBlocker()
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")), stagerOverride: blocker)
        await made.flow.refreshLive()

        let task = Task { try await made.flow.stageAndStart() }
        await blocker.waitStarted()
        // Trigger one concurrent refresh (even if the manifest conclusion changes it must not interrupt staging semantics).
        await made.flow.refresh()
        #expect(await made.flow.snapshot().status == .staging)

        blocker.release()
        try await task.value
        #expect(await made.engine.installed == [.p4])
    }

    /// Entering stageAndStart publishes .staging to the snapshot stream right away (the settings page uses it to disable repeated clicks).
    /// Only pins the publishing semantics, not the pacing of staging progress.
    @Test
    func stageStartPublishesStagingSnapshotToStream() async throws {
        let blocker = StagingBlocker()
        let made = make(manifestResult: .success(manifestWithP4("0.3.60")), stagerOverride: blocker)
        await made.flow.refreshLive()

        let statuses = FlowStatusRecorder()
        let consumer = Task {
            for await snapshot in await made.flow.makeSnapshotStream() {
                statuses.append(snapshot.status)
            }
        }
        defer { consumer.cancel() }

        let task = Task { try await made.flow.stageAndStart() }
        await blocker.waitStarted()
        // With the blocker preventing staging from completing, the staging snapshot must already have reached the subscriber.
        for _ in 0..<200 where !statuses.containsStaging() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(statuses.containsStaging())

        blocker.release()
        try await task.value
        #expect(await made.engine.installed == [.p4])
    }
}

private struct FirmwareInstallDeadlineExceeded: Error {}

/// Manually gated stager: stage() suspends until release(), used to create an in-progress staging.
/// Thread-safe state recorder on the snapshot stream subscription side (publish assertions need to collect across Tasks).
private final class FlowStatusRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [DeviceFirmwareRemotePlanStatus] = []

    func append(_ status: DeviceFirmwareRemotePlanStatus) {
        lock.lock(); defer { lock.unlock() }
        values.append(status)
    }

    func containsStaging() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return values.contains { if case .staging = $0 { return true } else { return false } }
    }
}

/// Manually gated stager: stage() suspends until release(), used to create an in-progress staging.
private final class StagingBlocker: RemoteDeviceFirmwareStagingPort, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var released = false

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func waitStarted() async {
        for _ in 0..<500 where !withLock({ started }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
    func release() {
        _ = withLock { released = true }
    }
    func stage(targets: DeviceUpdatePlannedTargets,
               manifestSource: any UpdateManifestSource,
               appVersion: String, channel: UpdateChannel,
               progress: (@Sendable (Int64) -> Void)?) async throws
        -> [DeviceFirmwareTarget: StagedDeviceFirmwareFiles] {
        _ = withLock { started = true }
        for _ in 0..<6000 {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(10))
            if withLock({ released }) { break }
        }
        progress?(targets.totalPackageBytes)
        return [.p4: StagedDeviceFirmwareFiles(
            imageURL: URL(fileURLWithPath: "/tmp/remote/p4.bin"),
            manifestURL: nil, totalBytes: targets.totalPackageBytes)]
    }
}
