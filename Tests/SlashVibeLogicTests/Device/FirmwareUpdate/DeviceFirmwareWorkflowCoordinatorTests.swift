import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeApplication
import Testing

@Suite
struct DeviceFirmwareWorkflowCoordinatorTests {
    @Test
    func endingFailedWorkCannotInterruptAnActiveWorkflow() async throws {
        let engine = WorkflowEngineDouble(connected: false)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx]))
        try await waitForCheck(engine)
        await #expect(throws: DeviceFirmwareUpdateError.busy) { try await workflow.resetFailedUpdate() }
        #expect(await engine.resets == 0)
        await workflow.cancelWaiting()
        _ = try await terminal(workflow)
    }

    @Test
    func resetReturnsOnlyAfterTheFailureHasBeenCleared() async throws {
        let engine = WorkflowEngineDouble(failingTarget: .rx)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.rx]))
        #expect(try await terminal(workflow).phase == .failed)
        let installed = await engine.installed

        try await workflow.resetFailedUpdate()

        #expect(await workflow.snapshot().phase == .idle)
        #expect(await engine.resets == 1)
        #expect(await engine.installed == installed)
        #expect(await engine.reconciled.isEmpty)
    }

    @Test(arguments: [DeviceFirmwareTarget.p4, .rx, .tx])
    func endingAnUncertainTaskAllowsRetryWithoutAutomaticInstallation(target: DeviceFirmwareTarget) async throws {
        let engine = WorkflowEngineDouble(failingTarget: target, uncertain: true)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([target]))
        #expect(try await terminal(workflow).phase == .outcomeUnknown)
        let installed = await engine.installed
        await engine.disconnect()
        try await workflow.resetFailedUpdate()
        #expect(try await terminal(workflow).phase == .idle)
        #expect(await engine.resets == 1)
        #expect(await engine.installed == installed)
        #expect(await engine.reconciled.isEmpty)
        await engine.allowRetry()
        await engine.connect()
        try await workflow.startStagedUpdate(files: staged([target]))
        #expect(try await terminal(workflow).phase == .succeeded)
    }

    @Test
    func selectedTargetsRunInOrderWithP4Last() async throws {
        let engine = WorkflowEngineDouble()
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.p4, .rx, .tx]))
        let result = try await terminal(workflow)
        #expect(result.phase == .succeeded)
        #expect(await engine.installed == [.tx, .rx, .p4])
        // Each target is installed from the package handed over for it.
        #expect(await engine.installedFiles.map(\.lastPathComponent) == ["tx.bin", "rx.bin", "p4.bin"])
        #expect(result.completedTargets == [.tx, .rx, .p4])
    }

    @Test(arguments: [true, false])
    func p4OnlyUpdatesWithoutControllerUSBIncludingOldReceiverBootstrap(uiSupported: Bool) async throws {
        let engine = WorkflowEngineDouble(uiSupported: uiSupported, connected: false)
        let workflow = make(engine: engine, connectionTimeout: .milliseconds(10))
        try await workflow.startStagedUpdate(files: staged([.p4]))
        let result = try await terminal(workflow)
        #expect(result.phase == .succeeded)
        #expect(result.completedTargets == [.p4])
        #expect(await engine.installed == [.p4])
        #expect(await engine.inspected == [.p4])
        #expect(await engine.controllerChecks == 0)
        #expect(await engine.displayPhases.contains(.waitingForController) == false)
    }
    @Test
    func missingReceiverPackageCannotPretendToSupportTheNewPage() async throws {
        let engine = WorkflowEngineDouble(uiSupported: false)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.rx]))
        #expect(try await terminal(workflow).phase == .failed)
        #expect(await engine.installed.isEmpty)
    }

    @Test
    func failureStopsRemainingTargetsAndRetainsCompletedOnes() async throws {
        let engine = WorkflowEngineDouble(failingTarget: .rx)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx, .rx, .p4]))
        let result = try await terminal(workflow)
        #expect(result.phase == .failed)
        #expect(result.completedTargets == [.tx])
        #expect(await engine.installed == [.tx, .rx])
    }

    @Test
    func emptyAndAlreadyCurrentPlansDoNotWriteFirmware() async throws {
        for targets in ([[], [.rx]] as [[DeviceFirmwareTarget]]) {
            let engine = WorkflowEngineDouble(alreadyCurrent: true)
            let workflow = make(engine: engine)
            try await workflow.startStagedUpdate(files: staged(targets))
            let result = try await terminal(workflow)
            #expect(await engine.installed.isEmpty)
            #expect(result.alreadyCurrentTargets == targets)
        }
    }

    @Test(arguments: [2, 3])
    func bootstrapCannotReflashEqualOrOlderP4(major: Int) async throws {
        let engine = WorkflowEngineDouble(uiSupported: false, connected: false)
        await engine.setRunning(target: .p4, major: major)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx, .p4]))
        #expect(try await terminal(workflow).phase == .failed)
        #expect(await engine.installed.isEmpty)
        #expect(await engine.inspected == [.p4])
        #expect(await engine.controllerChecks == 0)
    }

    // 8 package subsets × 27 independent older/equal/newer device combinations.
    @Test(arguments: 0..<8, 0..<27)
    func packageAndVersionMatrix(mask: Int, versions: Int) async throws {
        let targets: [DeviceFirmwareTarget] = [.tx, .rx, .p4]
        let running = [versions % 3 + 1, versions / 3 % 3 + 1, versions / 9 + 1]
        let selected = targets.indices.filter { mask & (1 << $0) != 0 }
        let engine = WorkflowEngineDouble()
        for index in targets.indices { await engine.setRunning(target: targets[index], major: running[index]) }
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged(selected.reversed().map { targets[$0] }))
        let result = try await terminal(workflow)
        let needsUpdate = selected.filter { running[$0] == 1 }.map { targets[$0] }
        let skipped = selected.filter { running[$0] != 1 }.map { targets[$0] }
        #expect(result.phase == (selected.isEmpty ? .idle : .succeeded))
        #expect(result.plannedTargets == selected.map { targets[$0] })
        #expect(result.completedTargets == needsUpdate)
        #expect(result.alreadyCurrentTargets == skipped)
        #expect(await engine.installed == needsUpdate)
        #expect(await engine.inspected == selected.map { targets[$0] })
        // Only TX has an independent presence gate (P4 USB Host); RX is decided by an inspect round trip.
        #expect(await engine.controllerChecks == selected.filter { targets[$0] == .tx }.count)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx, .p4], [false, true])
    func eachFailureCanResumeInSameOrRestartedApp(failed: DeviceFirmwareTarget, restart: Bool) async throws {
        let targets: [DeviceFirmwareTarget] = [.tx, .rx, .p4]
        let failedIndex = try #require(targets.firstIndex(of: failed))
        let engine = WorkflowEngineDouble(failingTarget: failed)
        let first = make(engine: engine)
        try await first.startStagedUpdate(files: staged(targets))
        let failure = try await terminal(first)
        #expect(failure.phase == .failed)
        #expect(failure.currentTarget == failed)
        #expect(failure.completedTargets == Array(targets.prefix(failedIndex)))
        await engine.allowRetry()
        let retry = restart ? make(engine: engine) : first
        try await retry.startStagedUpdate(files: staged(targets))
        let result = try await terminal(retry)
        #expect(result.phase == .succeeded)
        #expect(await engine.installed == Array(targets.suffix(from: failedIndex)))
        #expect(result.alreadyCurrentTargets == Array(targets.prefix(failedIndex)))
    }

    /// A batch started while an activation is pending does not write anything; once the pending target is reconciled, that batch continues the plan.
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx, .p4])
    func pendingActivationBlocksNewInstallAndReconcileContinuesThePlan(target: DeviceFirmwareTarget) async throws {
        let targets: [DeviceFirmwareTarget] = [.tx, .rx, .p4]
        let index = try #require(targets.firstIndex(of: target))
        let engine = WorkflowEngineDouble(failingTarget: target, uncertain: true)
        let first = make(engine: engine)
        try await first.startStagedUpdate(files: staged(targets))
        #expect(try await terminal(first).phase == .outcomeUnknown)
        await engine.allowRetry()
        let next = make(engine: engine)
        try await next.startStagedUpdate(files: staged(targets))
        let blocked = try await terminal(next)
        #expect(blocked.phase == .outcomeUnknown)
        #expect(blocked.currentTarget == target)
        #expect(await engine.installed.isEmpty)
        try await next.reconcile()
        let result = try await terminal(next)
        #expect(result.phase == .succeeded)
        #expect(await engine.reconciled == [target])
        #expect(await engine.installed == Array(targets.dropFirst(index + 1)))
        #expect(result.alreadyCurrentTargets == Array(targets.prefix(index + 1)))
    }

    @Test
    func failedReconciliationRetainsUnknownResultAndDoesNotStartOtherTargets() async throws {
        let engine = WorkflowEngineDouble(failingTarget: .tx, uncertain: true)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx, .rx, .p4]))
        #expect(try await terminal(workflow).phase == .outcomeUnknown)
        await engine.allowRetry()
        await engine.rejectReconciliation()
        try await workflow.reconcile()
        let result = try await terminal(workflow)
        #expect(result.phase == .outcomeUnknown)
        #expect(result.failure?.requiresReconciliation == true)
        #expect(result.currentTarget == .tx)
        #expect(await engine.installed.isEmpty)
    }

    /// A batch keeps its own packages, so a package change can only arrive as a new batch, and a new batch cannot start while an
    /// activation is pending. After an app restart there is no batch: the reconcile verifies the pending target and installs nothing.
    @Test
    func restartedAppReconcilesThePendingTargetWithoutABatchToContinue() async throws {
        let engine = WorkflowEngineDouble(failingTarget: .tx, uncertain: true)
        let first = make(engine: engine)
        try await first.startStagedUpdate(files: staged([.tx]))
        #expect(try await terminal(first).phase == .outcomeUnknown)
        await engine.allowRetry()

        let restarted = make(engine: engine)
        await restarted.refresh()
        try await restarted.reconcile()
        let result = try await terminal(restarted)
        #expect(result.phase == .idle)
        #expect(await engine.reconciled == [.tx])
        #expect(await engine.installed.isEmpty)
    }

    /// Within one app session the batch is still there: the reconcile verifies the pending target and resumes the rest of the same batch.
    @Test
    func reconcileResumesTheInterruptedBatchWithItsOwnPackages() async throws {
        let engine = WorkflowEngineDouble(failingTarget: .rx, uncertain: true)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx, .rx, .p4]))
        #expect(try await terminal(workflow).phase == .outcomeUnknown)
        await engine.allowRetry()
        try await workflow.reconcile()
        let result = try await terminal(workflow)
        #expect(result.phase == .succeeded)
        #expect(await engine.reconciled == [.rx])
        #expect(await engine.installed == [.p4])
        #expect(result.alreadyCurrentTargets == [.tx, .rx])
    }

    @Test
    func emptyBatchCannotMaskAPendingActivation() async throws {
        let engine = WorkflowEngineDouble(failingTarget: .tx, uncertain: true)
        let first = make(engine: engine)
        try await first.startStagedUpdate(files: staged([.tx]))
        #expect(try await terminal(first).phase == .outcomeUnknown)
        await engine.allowRetry()

        let emptyRelease = make(engine: engine)
        try await emptyRelease.startStagedUpdate(files: [:])
        let blocked = try await terminal(emptyRelease)
        #expect(blocked.phase == .outcomeUnknown)
        #expect(blocked.currentTarget == .tx)
        #expect(blocked.failure?.requiresReconciliation == true)
        #expect(await engine.installed.isEmpty)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx, .p4])
    func invalidPackageFailsBeforeUSBOrAnyFirmwareWrite(target: DeviceFirmwareTarget) async throws {
        let engine = WorkflowEngineDouble(preflightFailure: target)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx, .rx, .p4]))
        #expect(try await terminal(workflow).phase == .failed)
        #expect(await engine.installed.isEmpty)
        #expect(await engine.inspected.isEmpty)
        #expect(await engine.controllerChecks == 0)
    }

    @Test(arguments: [DeviceFirmwareTarget.tx, .rx])
    func peripheralInspectionFailureSkipsThatTargetAndContinuesOthers(target: DeviceFirmwareTarget) async throws {
        let engine = WorkflowEngineDouble(inspectionFailure: target)
        let targets: [DeviceFirmwareTarget] = [.tx, .rx, .p4]
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged(targets))
        let result = try await terminal(workflow)
        #expect(result.phase == .succeeded)
        #expect(result.unavailableTargets == [target])
        #expect(result.completedTargets == targets.filter { $0 != target })
        #expect(await engine.installed == targets.filter { $0 != target })
        // A target whose version read failed also genuinely attempted inspect, it just could not get the version.
        #expect(await engine.inspected == targets)
    }

    @Test
    func p4InspectionFailureStillFailsTheBatch() async throws {
        let engine = WorkflowEngineDouble(inspectionFailure: .p4)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx, .rx, .p4]))
        let result = try await terminal(workflow)
        #expect(result.phase == .failed)
        #expect(result.currentTarget == .p4)
        #expect(result.unavailableTargets.isEmpty)
        #expect(result.completedTargets == [.tx, .rx])
        #expect(await engine.installed == [.tx, .rx])
    }

    /// The device is online but reports no version: decided as install, and installed as usual (whether it is owed an update is decided by the planning layer from local records).
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx, .p4])
    func unknownVersionInstallsThatTarget(target: DeviceFirmwareTarget) async throws {
        let engine = WorkflowEngineDouble(versionMissing: target)
        let targets: [DeviceFirmwareTarget] = [.tx, .rx, .p4]
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged(targets))
        let result = try await terminal(workflow)
        #expect(result.phase == .succeeded)
        #expect(result.unavailableTargets.isEmpty)
        #expect(result.completedTargets == targets)
        #expect(await engine.installed == targets)
    }
    @Test
    func allControllerUnreachableFailsInsteadOfPretendingSuccess() async throws {
        let engine = WorkflowEngineDouble(connected: false)
        let workflow = make(engine: engine, connectionTimeout: .milliseconds(10))
        try await workflow.startStagedUpdate(files: staged([.tx]))
        let result = try await terminal(workflow)
        #expect(result.phase == .failed)
        #expect(result.unavailableTargets == [.tx])
        #expect(await engine.installed.isEmpty)
        #expect(await engine.inspected.isEmpty)
    }
    @Test
    func waitingCanBeCancelledAndRestartedWithoutLosingReservation() async throws {
        let engine = WorkflowEngineDouble(connected: false)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx]))
        try await waitForCheck(engine)
        await #expect(throws: DeviceFirmwareUpdateError.busy) { try await workflow.startStagedUpdate(files: staged([.tx])) }
        await workflow.cancelWaiting()
        #expect(try await terminal(workflow).phase == .idle)
        #expect(await engine.installed.isEmpty)
        #expect(await engine.displayPhases.last == .hidden)
        await engine.connect()
        try await workflow.startStagedUpdate(files: staged([.tx]))
        #expect(try await terminal(workflow).phase == .succeeded)
        #expect(await engine.installed == [.tx])
    }

    @Test
    func displayFailureCannotEraseTheUncertainActivation() async throws {
        let engine = WorkflowEngineDouble(failingTarget: .rx, uncertain: true, failErrorDisplay: true)
        let workflow = make(engine: engine)
        try await workflow.startStagedUpdate(files: staged([.tx, .rx, .p4]))
        let result = try await terminal(workflow)
        #expect(result.phase == .outcomeUnknown)
        #expect(result.failure?.requiresReconciliation == true)
        #expect(result.completedTargets == [.tx])
        #expect(result.currentTarget == .rx)
        #expect(await engine.installed == [.tx, .rx])
    }

    @Test(arguments: [true, false])
    func uncertainP4BootstrapCanStillBeQueriedThroughTheOldReceiver(connected: Bool) async throws {
        let engine = WorkflowEngineDouble(uiSupported: false, failingTarget: .p4, uncertain: true)
        let workflow = make(engine: engine, connectionTimeout: .milliseconds(100))
        try await workflow.startStagedUpdate(files: staged([.p4, .tx]))
        #expect(try await terminal(workflow).phase == .outcomeUnknown)
        await engine.allowRetry()
        await engine.rejectReconciliation()
        if !connected { await engine.disconnect() }
        try await workflow.reconcile()
        let result = try await terminal(workflow)
        #expect(await engine.reconciled == [.p4])
        #expect(await engine.controllerChecks == 0)
        #expect(result.phase == .outcomeUnknown)
        #expect(result.currentTarget == .p4)
        #expect(await engine.installed.isEmpty)
    }

    /// The reconciliation's controller gate belongs only to TX (USB is the write channel); RX goes through UART and P4 goes through the legacy receiver receipt, neither checks the controller.
    @Test(arguments: [DeviceFirmwareTarget.tx, .rx, .p4])
    func reconciliationControllerRequirementDependsOnTarget(target: DeviceFirmwareTarget) async throws {
        switch target {
        case .tx:
            let engine = WorkflowEngineDouble(failingTarget: .tx, uncertain: true)
            let workflow = make(engine: engine, connectionTimeout: .milliseconds(10))
            try await workflow.startStagedUpdate(files: staged([.tx]))
            #expect(try await terminal(workflow).phase == .outcomeUnknown)
            await engine.allowRetry()
            await engine.disconnect()
            try await workflow.reconcile()
            let result = try await terminal(workflow)
            #expect(result.phase == .outcomeUnknown)
            #expect(result.currentTarget == .tx)
            #expect(result.failure?.requiresReconciliation == true)
            #expect(await engine.reconciled.isEmpty)
            #expect(await engine.installed.isEmpty)
            #expect(await engine.controllerChecks >= 2)
        case .rx:
            let engine = WorkflowEngineDouble(failingTarget: .rx, uncertain: true)
            let workflow = make(engine: engine, connectionTimeout: .milliseconds(10))
            try await workflow.startStagedUpdate(files: staged([.rx]))
            #expect(try await terminal(workflow).phase == .outcomeUnknown)
            await engine.allowRetry()
            await engine.disconnect()
            try await workflow.reconcile()
            let result = try await terminal(workflow)
            #expect(result.phase == .succeeded)
            #expect(await engine.reconciled == [.rx])
            #expect(await engine.controllerChecks == 0)
        default:
            let engine = WorkflowEngineDouble(failingTarget: .p4, uncertain: true, connected: false)
            let workflow = make(engine: engine, connectionTimeout: .milliseconds(10))
            try await workflow.startStagedUpdate(files: staged([.p4]))
            #expect(try await terminal(workflow).phase == .outcomeUnknown)
            await engine.allowRetry()
            try await workflow.reconcile()
            let result = try await terminal(workflow)
            #expect(result.phase == .succeeded)
            #expect(result.alreadyCurrentTargets == [.p4])
            #expect(await engine.reconciled == [.p4])
            #expect(await engine.installed.isEmpty)
            #expect(await engine.controllerChecks == 0)
        }
    }

    private func waitForCheck(_ engine: WorkflowEngineDouble) async throws {
        for _ in 0..<200 {
            if await engine.controllerChecks > 0 { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw DeviceFirmwareUpdateError.invalidRequest("Controller gate was never reached")
    }

    private func make(engine: WorkflowEngineDouble, connectionTimeout: Duration = .seconds(2)) -> DeviceFirmwareWorkflowCoordinator {
        let screen = ScreenFirmwareUpdateCoordinator(transfer: WorkflowScreenDouble(), deviceInspector: WorkflowScreenDouble(),
            activationJournal: WorkflowScreenDouble())
        return DeviceFirmwareWorkflowCoordinator(device: engine, screen: screen, controller: engine,
            display: engine, controllerSettleTimeout: connectionTimeout, controllerPollInterval: .milliseconds(10))
    }

    /// Stand-in staged packages, one per target; the engine double reads only which target a package belongs to.
    private func staged(_ targets: [DeviceFirmwareTarget]) -> [DeviceFirmwareTarget: StagedDeviceFirmwareFiles] {
        Dictionary(uniqueKeysWithValues: targets.map { target in
            (target, StagedDeviceFirmwareFiles(imageURL: URL(fileURLWithPath: "/tmp/staged/\(target.rawValue).bin"),
                manifestURL: target == .p4 ? nil : URL(fileURLWithPath: "/tmp/staged/\(target.rawValue).json"),
                assetsURL: nil, totalBytes: 10))
        })
    }

    private func terminal(_ workflow: DeviceFirmwareWorkflowCoordinator) async throws -> DeviceFirmwareWorkflowSnapshot {
        for _ in 0..<500 {
            let value = await workflow.snapshot()
            if !value.isWorking { return value }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Workflow did not complete")
        return await workflow.snapshot()
    }
}

actor WorkflowEngineDouble: DeviceFirmwareWorkflowPort, ControllerUSBSource, DeviceFirmwareWorkflowPresentationPort {
    var resets = 0
    var installed: [DeviceFirmwareTarget] = []
    /// The image the workflow handed over for each install, in call order.
    var installedFiles: [URL] = []
    var inspected: [DeviceFirmwareTarget] = []
    var reconciled: [DeviceFirmwareTarget] = []
    var controllerChecks = 0
    var displayPhases: [DeviceFirmwareDisplayPhase] = []
    private var connected: Bool
    private var reconciliationFails = false
    private let preflightFailure: DeviceFirmwareTarget?
    private let inspectionFailure: DeviceFirmwareTarget?
    private let versionMissing: DeviceFirmwareTarget?
    private let disconnectAfter: DeviceFirmwareTarget?
    private let failErrorDisplay: Bool
    private var uiSupported: Bool
    private var failingTarget: DeviceFirmwareTarget?
    private var running: [String: Int]
    private let uncertain: Bool
    private var pending: DeviceFirmwareTarget?
    private var current = DeviceFirmwareUpdateSnapshot(target: .p4)

    init(uiSupported: Bool = true, failingTarget: DeviceFirmwareTarget? = nil, alreadyCurrent: Bool = false, uncertain: Bool = false,
         preflightFailure: DeviceFirmwareTarget? = nil, inspectionFailure: DeviceFirmwareTarget? = nil,
         versionMissing: DeviceFirmwareTarget? = nil,
         disconnectAfter: DeviceFirmwareTarget? = nil, connected: Bool = true, failErrorDisplay: Bool = false) {
        self.preflightFailure = preflightFailure; self.inspectionFailure = inspectionFailure
        self.versionMissing = versionMissing
        self.disconnectAfter = disconnectAfter; self.connected = connected; self.failErrorDisplay = failErrorDisplay
        self.uiSupported = uiSupported; self.failingTarget = failingTarget; self.uncertain = uncertain
        self.running = ["p4": alreadyCurrent ? 2 : 1, "tx": alreadyCurrent ? 2 : 1, "rx": alreadyCurrent ? 2 : 1]
    }
    func snapshot() -> DeviceFirmwareUpdateSnapshot { current }
    func resetFailedUpdate() {
        resets += 1; pending = nil; current = .init(target: .p4)
    }
    func status(target: DeviceFirmwareTarget) -> DeviceFirmwareUpdateSnapshot { current }
    func makeSnapshotStream() -> AsyncStream<DeviceFirmwareUpdateSnapshot> { AsyncStream { $0.finish() } }
    func preflight(target: DeviceFirmwareTarget, files: StagedDeviceFirmwareFiles) throws -> DeviceFirmwareImageMetadata {
        if target == preflightFailure { throw DeviceFirmwareUpdateError.invalidRequest("Corrupt test package") }
        return .init(target: target, productID: target.rawValue, version: "2.0.0", revision: 0x02000000, byteCount: 1, sha256: "test")
    }
    func inspect(target: DeviceFirmwareTarget, workflowID: UUID?) throws -> DeviceFirmwareUpdateSnapshot {
        #expect(workflowID != nil)
        inspected.append(target)
        if target == inspectionFailure { throw ScreenFirmwareDeviceInspectionError.responseTimeout }
        var value = DeviceFirmwareUpdateSnapshot(target: target)
        if target == versionMissing { return value }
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
    func setRunning(target: DeviceFirmwareTarget, major: Int) { running[target.rawValue] = major }
    func allowRetry() { failingTarget = nil; installed = []; installedFiles = [] }
    func rejectReconciliation() { reconciliationFails = true }
    func connect() { connected = true }
    func disconnect() { connected = false }
    func install(target: DeviceFirmwareTarget, files: StagedDeviceFirmwareFiles, workflowID: UUID?) throws -> DeviceFirmwareUpdateSnapshot {
        #expect(workflowID != nil)
        installed.append(target)
        installedFiles.append(files.imageURL)
        if failingTarget == target {
            current = .init(target: target, phase: uncertain ? .outcomeUnknown : .failed)
            current.failure = .init(description: "test failure", requiresReconciliation: uncertain)
            if uncertain { pending = target; running[target.rawValue] = 2 }
            throw DeviceFirmwareUpdateError.installationUnverified
        }
        running[target.rawValue] = 2
        if target == disconnectAfter { connected = false }
        if target == .p4 { uiSupported = true }
        current = .init(target: target, phase: .succeeded)
        return current
    }
    func reconcile(target: DeviceFirmwareTarget) throws -> DeviceFirmwareUpdateSnapshot {
        #expect(pending == target)
        reconciled.append(target)
        if reconciliationFails { throw DeviceFirmwareUpdateError.installationUnverified }
        pending = nil
        current = .init(target: target, phase: .succeeded)
        return current
    }
    func checkControllerUSB() -> ControllerUSBObservation {
        controllerChecks += 1
        return .init(connected: connected, protocolReady: connected)
    }
    func presentFirmwareWorkflow(_ state: DeviceFirmwareDisplayState) throws {
        displayPhases.append(state.phase)
        if state.phase == .failed && failErrorDisplay { throw DeviceFirmwareDisplayError.transport("test display failure") }
        if !uiSupported { throw DeviceFirmwareDisplayError.unsupported }
    }
}

struct WorkflowScreenDouble: ScreenFirmwareTransferPort, ScreenFirmwareDeviceInspector, ScreenFirmwareActivationJournalStore {
    func prepare(image: ScreenFirmwareImageArtifact, progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void) async throws -> ScreenFirmwarePreparedTransfer {
        throw DeviceFirmwareUpdateError.invalidRequest("unused")
    }
    func sendActivationEnd() async throws {}
    func release() async {}
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func queryRunningFirmwareVersion() async throws -> String { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func load() async throws -> ScreenFirmwareActivationRecord? { nil }
    func reserve(_ record: ScreenFirmwareActivationRecord) async throws -> ScreenFirmwareActivationReservation { .reserved }
    func resolve(operationID: UUID) async throws -> Bool { true }
}
