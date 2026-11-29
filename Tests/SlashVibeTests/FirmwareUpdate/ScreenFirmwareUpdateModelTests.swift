import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp

@Suite
@MainActor
struct ScreenFirmwareUpdateModelTests {
    // MARK: - Device reading invariants (across disconnects and OTA freeze)

    /// Readouts only accept real observations: frozen while OTA is shown, refreshed on the new state after closing; when a disconnect brings no new observation,
    /// the last observation and its timestamp are kept.
    @Test
    func settingsReadoutIsFrozenDuringOTAAndRefreshesAfterClosing() {
        var readout = DeviceFirmwareReadout()
        let old = ScreenConnectionState(phase: .ready,
            deviceInfo: .init(deviceID: "Screen-1", firmwareVersion: "1.2.0", transportKind: .cdc),
            updatedAt: Date(timeIntervalSince1970: 100))
        readout.receive(old, isFirmwarePresented: false)
        let initial = readout
        readout.receive(.disconnected, isFirmwarePresented: true)
        #expect(readout == initial)
        let restarted = ScreenConnectionState(phase: .ready,
            deviceInfo: .init(deviceID: "Screen-1", firmwareVersion: "1.3.0", transportKind: .cdc),
            updatedAt: Date(timeIntervalSince1970: 200))
        readout.receive(restarted, isFirmwarePresented: true)
        #expect(readout == initial)
        readout.receive(restarted, isFirmwarePresented: false)
        #expect(readout.isConnected)
        #expect(readout.info?.firmwareVersion == "1.3.0")
        readout.receive(.disconnected, isFirmwarePresented: false)
        #expect(!readout.isConnected)
        #expect(readout.info?.deviceID == "Screen-1")
        #expect(readout.info?.firmwareVersion == "1.3.0")
        #expect(readout.receivedAt == Date(timeIntervalSince1970: 200))
    }

    // MARK: - Model behavior: live read check / gate / one-click

    @Test(arguments: [DeviceFirmwareWorkflowPhase.preparing, .waitingForController, .installing])
    func activeWorkflowDoesNotOfferFailedTaskRecovery(phase: DeviceFirmwareWorkflowPhase) async {
        let coordinator = WorkflowModelDouble(phase: phase)
        let model = ScreenFirmwareUpdateModel(coordinator: coordinator,
            remoteFlow: RemoteFlowModelDouble(outcome: .busyDeferred), isServiceActive: { false })
        let subscription = Task { await model.start() }
        defer { subscription.cancel() }
        await waitHydrated(model)
        #expect(!model.uiState.canResetFailure)
        await model.execute(.resetFailed)
        #expect(await coordinator.resets == 0)
    }

    @Test(arguments: [DeviceFirmwareWorkflowPhase.failed, .outcomeUnknown])
    func failedTaskHasAnExitThatRestoresTheInstallButton(phase: DeviceFirmwareWorkflowPhase) async {
        let coordinator = WorkflowModelDouble(phase: phase)
        let remote = RemoteFlowModelDouble(outcome: .adjudicated)
        let model = ScreenFirmwareUpdateModel(coordinator: coordinator,
            remoteFlow: remote, isServiceActive: { true })
        let subscription = Task { await model.start() }
        defer { subscription.cancel() }
        await waitHydrated(model)
        #expect(model.uiState.canResetFailure)
        // Ending a failed task falls back to the precondition segment: the install button recovers with the remote availability arbitration, and installation is not triggered automatically.
        await remote.settleUpdate()
        await model.execute(.resetFailed)
        await waitUntil { [model] in model.uiState.snapshot.phase == .idle }
        #expect(await coordinator.resets == 1)
        #expect(model.uiState.canInstall)
        #expect(!model.uiState.canResetFailure)
        #expect(await remote.stageStarts == 0)
    }

    @Test
    func skippedTargetHintRequiresTheTargetToHaveAPendingUpdate() {
        var state = ScreenFirmwareUpdateUIState()
        state.snapshot.phase = .succeeded
        state.snapshot.unavailableTargets = [.tx, .rx]
        // Only skipped ends whose check arbitration is behind (an update is available) are prompted; TX is already latest or its version is unknown at check time.
        state.remote.status = .update(setID: "set", targets: [.rx])
        #expect(state.pendingSkippedTargets == [.rx])
        state.snapshot.unavailableTargets = [.tx]
        #expect(state.pendingSkippedTargets.isEmpty)
        // With no update arbitration (not checked / already latest / gate failed), no skipped end is prompted.
        state.remote.status = .upToDate
        #expect(state.pendingSkippedTargets.isEmpty)
    }

    @Test
    func screenOfflineLandsDeviceNotConnectedPhase() async {
        let workflow = WorkflowModelDouble()
        let remote = RemoteFlowModelDouble(
            outcome: .adjudicated, publishOnLive: .update(setID: "s1", targets: [.p4]),
            publishProbesOnLive: .screenOffline)
        let model = ScreenFirmwareUpdateModel(coordinator: workflow, remoteFlow: remote, isServiceActive: { true })
        let subscription = Task { await model.start() }
        defer { subscription.cancel() }
        await waitHydrated(model)
        await waitUntil { [model] in
            !model.uiState.isChecking && model.uiState.remote.probes != nil
        }
        // A live read has happened and the screen is offline: the whole page shows "device not connected", and the owed arbitration is kept (the installable set is empty).
        #expect(await remote.liveCalls == 1)
        #expect(model.uiState.remote.probes == .screenOffline)
        #expect(model.uiState.phase == .deviceNotConnected)
        #expect(!model.uiState.canInstall)
        // Not checked is an independent phase: it is not checking (an undecided automatic first check is no longer an optimistic state).
        var ui = model.uiState
        ui.remote.status = .notChecked
        #expect(DeviceFirmwarePresentation.project(
            remote: ui.remote, workflow: ui.snapshot, isChecking: false, servicesActive: true) == .notChecked)
    }

    @Test
    func voiceDeferredKeepsNotCheckedWithHint() async {
        let workflow = WorkflowModelDouble()
        let remote = RemoteFlowModelDouble(outcome: .voiceDeferred)
        let model = ScreenFirmwareUpdateModel(coordinator: workflow, remoteFlow: remote, isServiceActive: { true })
        let subscription = Task { await model.start() }
        defer { subscription.cancel() }
        await waitHydrated(model)
        await waitUntil { [model] in !model.uiState.isChecking && model.uiState.voiceDeferred }
        #expect(model.uiState.remote.status == .notChecked)
        #expect(model.uiState.phase == .notChecked)
        // Yielding does not count as failure: no error copy remains.
        #expect(model.uiState.actionErrorMessage == nil)
    }

    @Test
    func checkRunsOptimisticallyThenLandsAvailable() async {
        let workflow = WorkflowModelDouble()
        let remote = RemoteFlowModelDouble(outcome: .adjudicated)
        let model = ScreenFirmwareUpdateModel(coordinator: workflow, remoteFlow: remote, isServiceActive: { true })
        let subscription = Task { await model.start() }
        defer { subscription.cancel() }
        await waitHydrated(model)
        // The first check (runCheck) is triggered automatically from notChecked: wait for it to settle.
        await waitUntil { [model] in
            !model.uiState.isChecking && model.uiState.remote.probes != nil
        }
        #expect(await remote.liveCalls == 1)
        #expect(model.uiState.remote.probes == onlineProbes())
        // The arbitration has an update and the owed end is connected: one-click is available.
        await remote.settleUpdate()
        await waitUntil { [model] in model.uiState.remote.status == .update(setID: "s1", targets: [.p4]) }
        #expect(model.uiState.phase == .available)
        #expect(model.uiState.canInstall)
    }

    @Test
    func oneClickDelegatesToStageAndStartAndCancellationStillRoutes() async throws {
        let workflow = WorkflowModelDouble()
        let remote = RemoteFlowModelDouble(outcome: .adjudicated)
        let model = ScreenFirmwareUpdateModel(coordinator: workflow, remoteFlow: remote, isServiceActive: { true })
        let subscription = Task { await model.start() }
        defer { subscription.cancel() }
        await waitHydrated(model)
        await remote.settleUpdate()
        await waitUntil { [model] in
            if case .update = model.uiState.remote.status { return true }
            return false
        }
        // One-click goes through stageAndStart (triggered asynchronously, with staging suspended on the double's gate).
        await remote.beginHoldingStage()
        model.perform(.install)
        await waitUntil { [remote] in await remote.stageStarts >= 1 }
        // Staging in progress: it cannot be clicked repeatedly (the second click is stopped by canInstall).
        #expect(!model.uiState.canInstall)
        model.perform(.install)
        await remote.releaseStage()
        await waitUntil { [model] in model.uiState.remote.status == .upToDate }
        #expect(await remote.stageStarts == 1)
        // The workflow waiting phase can still be cancelled.
        await workflow.setPhase(.waitingForController)
        await waitUntil { [model] in model.uiState.snapshot.phase == .waitingForController }
        await model.execute(.cancelWaiting)
        #expect(await workflow.cancels == 1)
    }

    /// After the service recovers, recheck: the error from the previous round's failed action does not survive across checks (a success-state page leaves no red text).
    @Test
    func refreshClearsStaleActionErrorAfterStagingFailure() async throws {
        let workflow = WorkflowModelDouble()
        let remote = RemoteFlowModelDouble(outcome: .adjudicated)
        let model = ScreenFirmwareUpdateModel(coordinator: workflow, remoteFlow: remote, isServiceActive: { true })
        let subscription = Task { await model.start() }
        defer { subscription.cancel() }
        await waitHydrated(model)
        await remote.settleUpdate()
        await waitUntil { [model] in model.uiState.phase == .available }

        await remote.setStageFailure(URLError(.timedOut))
        model.perform(.install)
        await waitUntil { [model] in model.uiState.actionErrorMessage != nil }
        guard case .failed = model.uiState.remote.status else {
            Issue.record("expected failed remote status after staging failure")
            return
        }

        await remote.settleUpdate()
        await model.execute(.refresh)
        #expect(model.uiState.actionErrorMessage == nil)
        await waitUntil { [model] in model.uiState.phase == .available }
    }

    /// Refreshing a failed task: reset the local failed state first and re-check only if the reset succeeds; if the reset fails, stay in the failed phase and surface the error.
    /// Neither path triggers an install automatically.
    @Test(arguments: [FailedResetOutcome.succeeds, .throwsBusy, .reportsFailure])
    func refreshResetsTheFailedWorkflowBeforeCheckingAgain(outcome: FailedResetOutcome) async {
        let workflow = WorkflowModelDouble(
            phase: .failed,
            resetFails: outcome != .succeeds,
            resetThrows: outcome == .throwsBusy
        )
        let remote = RemoteFlowModelDouble(outcome: .adjudicated,
            publishOnLive: .update(setID: "s1", targets: [.p4]))
        let model = ScreenFirmwareUpdateModel(coordinator: workflow, remoteFlow: remote,
            isServiceActive: { false })
        await model.start()
        await waitUntil { model.uiState.snapshot.phase == .failed }

        await model.execute(.refresh)

        #expect(await workflow.resets == 1)
        switch outcome {
        case .succeeds:
            #expect(await remote.liveCalls == 1)
            await waitUntil { model.uiState.phase == .available }
            #expect(model.uiState.phase == .available)
            #expect(model.uiState.canInstall)
        case .throwsBusy:
            #expect(await remote.liveCalls == 0)
            #expect(model.uiState.phase == .failed)
            #expect(model.uiState.actionErrorMessage != nil)
            #expect(!model.uiState.isBusy)
        case .reportsFailure:
            #expect(await remote.liveCalls == 0)
            #expect(model.uiState.phase == .failed)
            #expect(model.uiState.snapshot.failure?.description == "Local reset failed")
            #expect(!model.uiState.isBusy)
        }
        #expect(await remote.stageStarts == 0)
    }

    @Test
    func refreshWaitsForResetAndIgnoresRepeatedRefresh() async {
        let workflow = WorkflowModelDouble(phase: .failed)
        await workflow.holdNextReset()
        let remote = RemoteFlowModelDouble(outcome: .adjudicated,
            publishOnLive: .upToDate)
        let model = ScreenFirmwareUpdateModel(coordinator: workflow, remoteFlow: remote,
            isServiceActive: { false })
        await model.start()
        await waitUntil { model.uiState.snapshot.phase == .failed }
        let refresh = Task { await model.execute(.refresh) }
        await waitUntil { await workflow.resets == 1 }

        #expect(model.uiState.isBusy)
        await model.execute(.refresh)
        #expect(await workflow.resets == 1)
        #expect(await remote.liveCalls == 0)
        await workflow.finishReset()
        await refresh.value

        #expect(await remote.liveCalls == 1)
        await waitUntil { model.uiState.phase == .upToDate }
        #expect(model.uiState.phase == .upToDate)
        #expect(await remote.stageStarts == 0)
    }

    @Test
    func refreshCannotDiscardUnknownInstallationOutcome() async {
        let workflow = WorkflowModelDouble(phase: .outcomeUnknown, requiresReconciliation: true)
        let remote = RemoteFlowModelDouble(outcome: .adjudicated,
            publishOnLive: .upToDate)
        let model = ScreenFirmwareUpdateModel(coordinator: workflow, remoteFlow: remote,
            isServiceActive: { false })
        await model.start()
        await waitUntil { model.uiState.phase == .pendingRestart }

        await model.execute(.refresh)

        #expect(await workflow.resets == 0)
        #expect(model.uiState.phase == .pendingRestart)
        #expect(!model.uiState.canInstall)
        #expect(await remote.stageStarts == 0)
    }

    private func onlineProbes() -> DeviceFirmwareProbes {
        .init(p4: .connected(P4FirmwareVersion(string: "1.2.0")),
              tx: .connected(TXFirmwareVersion(string: "1.1.0.100")),
              rx: .connected(RXFirmwareVersion(string: "1.0.0.37")))
    }

    private func waitHydrated(_ model: ScreenFirmwareUpdateModel) async {
        await waitUntil { [model] in model.uiState.isHydrated }
        #expect(model.uiState.isHydrated)
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<500 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// The three ways a failed-task reset settles: success, thrown error, non-throwing reported failure.
enum FailedResetOutcome: Sendable, Equatable {
    case succeeds
    case throwsBusy
    case reportsFailure
}

actor WorkflowModelDouble: DeviceFirmwareWorkflowCoordination {
    private var value = DeviceFirmwareWorkflowSnapshot()
    private var continuation: AsyncStream<DeviceFirmwareWorkflowSnapshot>.Continuation?
    var cancels = 0
    var resets = 0
    private let resetFails: Bool
    private let resetThrows: Bool
    private var holdingReset = false
    private var resetGate: CheckedContinuation<Void, Never>?
    init(targets: [DeviceFirmwareTarget] = [.rx], phase: DeviceFirmwareWorkflowPhase = .idle, resetFails: Bool = false, resetThrows: Bool = true, requiresReconciliation: Bool = false) {
        self.resetFails = resetFails
        self.resetThrows = resetThrows
        value.plannedTargets = targets; value.phase = phase
        if requiresReconciliation {
            value.failure = .init(description: "Installation result unknown", requiresReconciliation: true)
        }
    }
    func snapshot() -> DeviceFirmwareWorkflowSnapshot { value }
    func refresh() {}
    func makeSnapshotStream() -> AsyncStream<DeviceFirmwareWorkflowSnapshot> {
        AsyncStream { continuation in self.continuation = continuation; continuation.yield(value) }
    }
    func startBundledUpdate() {
        value.phase = .waitingForController; continuation?.yield(value)
    }
    func cancelWaiting() { cancels += 1; value.phase = .idle; continuation?.yield(value) }
    func reconcile() {}
    func resetFailedUpdate() async throws {
        resets += 1
        if holdingReset { await withCheckedContinuation { resetGate = $0 } }
        if resetFails {
            if resetThrows { throw DeviceFirmwareUpdateError.busy }
            value.failure = .init(description: "Local reset failed", requiresReconciliation: false)
            continuation?.yield(value)
            return
        }
        value.phase = .idle
        continuation?.yield(value)
    }
    func holdNextReset() { holdingReset = true }
    func finishReset() { resetGate?.resume(); resetGate = nil; holdingReset = false }
    func setPhase(_ phase: DeviceFirmwareWorkflowPhase) {
        value.phase = phase; continuation?.yield(value)
    }
}

actor RemoteFlowModelDouble: DeviceFirmwareRemoteFlowCoordination {
    private var value = DeviceFirmwareRemotePlanSnapshot()
    private var continuation: AsyncStream<DeviceFirmwareRemotePlanSnapshot>.Continuation?
    private let outcome: DeviceFirmwareLiveCheckOutcome
    /// The arbitration published along with refreshLive settling (simulating the snapshot event the real flow commits).
    private let publishOnLive: DeviceFirmwareRemotePlanStatus?
    private let publishProbesOnLive: DeviceFirmwareProbes?
    private var holdingStage = false
    private var stageFailure: (any Error)?
    private(set) var liveCalls = 0
    private(set) var stageStarts = 0

    init(outcome: DeviceFirmwareLiveCheckOutcome,
         publishOnLive: DeviceFirmwareRemotePlanStatus? = nil,
         publishProbesOnLive: DeviceFirmwareProbes? = nil) {
        self.outcome = outcome
        self.publishOnLive = publishOnLive
        self.publishProbesOnLive = publishProbesOnLive
    }

    func refresh() {}
    func refreshLive() -> DeviceFirmwareLiveCheckOutcome {
        liveCalls += 1
        // Consistent with the real flow: a live read always produces a connection snapshot (when not explicitly specified, all three ends are online).
        value.probes = publishProbesOnLive ?? DeviceFirmwareProbes(
            p4: .connected(P4FirmwareVersion(string: "1.2.0")),
            tx: .connected(TXFirmwareVersion(string: "1.1.0.100")),
            rx: .connected(RXFirmwareVersion(string: "1.0.0.37")))
        if let publishOnLive {
            value.status = publishOnLive
        }
        continuation?.yield(value)
        return outcome
    }
    func snapshot() -> DeviceFirmwareRemotePlanSnapshot { value }
    func makeSnapshotStream() -> AsyncStream<DeviceFirmwareRemotePlanSnapshot> {
        AsyncStream { continuation in self.continuation = continuation; continuation.yield(self.value) }
    }
    func stageAndStart() async throws {
        stageStarts += 1
        // Consistent with the real flow: entering staging publishes a .staging snapshot (the UI disables repeated clicks accordingly).
        value.status = .staging
        continuation?.yield(value)
        if let stageFailure {
            var failed = value
            failed.status = .failed(description: stageFailure.localizedDescription, retryable: true)
            value = failed
            continuation?.yield(failed)
            throw stageFailure
        }
        while holdingStage {
            try await Task.sleep(for: .milliseconds(10))
        }
        var done = value
        done.status = .upToDate
        done.plan = nil
        value = done
        continuation?.yield(done)
    }
    func settleUpdate() {
        value.status = .update(setID: "s1", targets: [.p4])
        continuation?.yield(value)
    }
    func setStageFailure(_ error: (any Error)?) {
        stageFailure = error
    }
    func beginHoldingStage() {
        holdingStage = true
    }
    func releaseStage() {
        holdingStage = false
    }
}
