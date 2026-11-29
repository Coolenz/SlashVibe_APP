import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols

protocol DeviceFirmwareWorkflowCoordination: Sendable {
    func snapshot() async -> DeviceFirmwareWorkflowSnapshot
    func makeSnapshotStream() async -> AsyncStream<DeviceFirmwareWorkflowSnapshot>
    func refresh() async
    func startBundledUpdate() async throws
    func cancelWaiting() async
    func reconcile() async throws
    func resetFailedUpdate() async throws
}
extension DeviceFirmwareWorkflowCoordinator: DeviceFirmwareWorkflowCoordination {}

protocol DeviceFirmwareRemoteFlowCoordination: Sendable {
    func refresh() async
    /// Page check entry: three-end connection snapshot and verdict (voice yielding / mutual-exclusion yielding do not change the verdict state).
    func refreshLive() async -> DeviceFirmwareLiveCheckOutcome
    func stageAndStart() async throws
    func snapshot() async -> DeviceFirmwareRemotePlanSnapshot
    func makeSnapshotStream() async -> AsyncStream<DeviceFirmwareRemotePlanSnapshot>
}
extension DeviceFirmwareRemoteUpdateFlow: DeviceFirmwareRemoteFlowCoordination {}

struct ScreenFirmwareUpdateUIState: Equatable {
    /// Install segment snapshot (workflow): after the one-tap update is triggered, it takes over phase presentation starting from preparing.
    var snapshot = DeviceFirmwareWorkflowSnapshot()
    /// Pre-segment verdict (manifest check + staging download progress) and the most recent three-end connection snapshot.
    var remote = DeviceFirmwareRemotePlanSnapshot()
    /// The previous check yielded to recording: the phase stays at unchecked, with a hint to retry later.
    var voiceDeferred = false
    var isHydrated = false
    var isChecking = false
    var actionErrorMessage: String?

    var phase: FirmwareUpdatePresentationPhase {
        DeviceFirmwarePresentation.project(
            remote: remote,
            workflow: snapshot,
            isChecking: isChecking,
            servicesActive: servicesActive)
    }
    var servicesActive = false

    /// Operation in progress = optimistic check / staging download / workflow running.
    var isBusy: Bool {
        isChecking || remote.status == .staging || snapshot.isWorking
    }

    /// One-tap update is clickable: there is a connected end in arrears, or a retryable staging failure, and not in any in-progress phase.
    var canInstall: Bool {
        isHydrated && !isBusy
            && ((phase == .available && !remote.installableTargets.isEmpty) || isRetryableStagingFailure)
    }
    var isRetryableStagingFailure: Bool {
        if case .stagingFailed(_, let retryable) = phase { return retryable }
        return false
    }
    /// Recognizes only workflow terminal states (failed / outcomeUnknown) and does not use the projected phase: verification unknown midway through installing
    /// is also projected as "incomplete", and the reset button must not appear then.
    var canResetFailure: Bool { isHydrated && (snapshot.phase == .failed || snapshot.phase == .outcomeUnknown) }

    /// The ends worth flagging "not updated this time" on the upgrade-complete page = check-verdict arrears ∩ skipped this execution because not connected.
    /// Ends already up to date at check time are not in arrears and naturally are not flagged.
    var pendingSkippedTargets: [DeviceFirmwareTarget] {
        guard case .update(_, let targets) = remote.status else { return [] }
        return snapshot.unavailableTargets.filter { targets.contains($0) }
    }
}

enum ScreenFirmwareUpdateAction { case install, cancelWaiting, resetFailed, refresh }

@MainActor
final class ScreenFirmwareUpdateModel: ObservableObject {
    @Published private(set) var uiState = ScreenFirmwareUpdateUIState()
    private let coordinator: any DeviceFirmwareWorkflowCoordination
    private let remoteFlow: any DeviceFirmwareRemoteFlowCoordination
    private let isServiceActive: () -> Bool
    private var streamTasks: [Task<Void, Never>] = []

    init(coordinator: any DeviceFirmwareWorkflowCoordination,
         remoteFlow: any DeviceFirmwareRemoteFlowCoordination,
         isServiceActive: @escaping () -> Bool) {
        self.coordinator = coordinator
        self.remoteFlow = remoteFlow
        self.isServiceActive = isServiceActive
    }

    func perform(_ action: ScreenFirmwareUpdateAction) {
        Task { await Task.yield(); await execute(action) }
    }

    func start() async {
        var value = uiState
        value.servicesActive = isServiceActive()
        uiState = value
        await coordinator.refresh()
        subscribeStreams()
        var hydrated = uiState
        hydrated.isHydrated = true
        uiState = hydrated
        // The service is activated but has never made a verdict (the automatic first check did not land): do a check as soon as the page opens.
        if uiState.remote.status == .notChecked, isServiceActive() {
            await runCheck()
        }
    }

    private func subscribeStreams() {
        guard streamTasks.isEmpty else { return }
        streamTasks.append(Task { [weak self, remoteFlow] in
            for await snapshot in await remoteFlow.makeSnapshotStream() {
                guard let self else { return }
                var value = self.uiState
                value.remote = snapshot
                value.servicesActive = self.isServiceActive()
                self.uiState = value
            }
        })
        streamTasks.append(Task { [weak self, coordinator] in
            for await snapshot in await coordinator.makeSnapshotStream() {
                guard let self else { return }
                var value = self.uiState
                value.snapshot = snapshot
                value.actionErrorMessage = nil
                value.servicesActive = self.isServiceActive()
                self.uiState = value
            }
        })
    }

    /// Check entry: optimistic "Checking", handing off to the flow for the three-end connection snapshot (P4 first, voice yields)
    /// and manifest verdict. When the refreshLive conclusion equals the old state there is no snapshot event, and isChecking is cleared
    /// based on the await returning.
    private func runCheck(resetFailure: Bool = false) async {
        guard !uiState.isBusy else { return }
        // Same source as page open: first re-read the workflow source of truth, so pending intents (waiting for device restart) converge at this step,
        // otherwise "Re-check" can never break through the pending presentation left by the previous round.
        await coordinator.refresh()
        // Reset only the batches that explicitly failed this round; pending intents wait for a device observation to conclude, and a refresh must not archive them.
        let shouldResetFailure = resetFailure && uiState.snapshot.phase == .failed
        // A re-check revokes the authority of the old error: the copy of the previous round's action failure does not survive across checks,
        // otherwise red text would still hang on the page after the success state is restored (the remote verdict stream does not clear action errors).
        if uiState.actionErrorMessage != nil {
            var value = uiState
            value.actionErrorMessage = nil
            uiState = value
        }
        var value = uiState
        value.isChecking = true
        value.voiceDeferred = false
        value.servicesActive = isServiceActive()
        uiState = value
        if shouldResetFailure {
            do {
                try await coordinator.resetFailedUpdate()
                var value = uiState
                value.snapshot = await coordinator.snapshot()
                value.isChecking = value.snapshot.phase == .idle
                uiState = value
                guard value.snapshot.phase == .idle else { return }
            } catch {
                var value = uiState
                value.isChecking = false
                value.actionErrorMessage = UpdateFailureCopy.describe(error)
                uiState = value
                return
            }
        }
        let outcome = await remoteFlow.refreshLive()
        var done = uiState
        done.isChecking = false
        done.servicesActive = isServiceActive()
        switch outcome {
        case .adjudicated:
            break
        case .voiceDeferred:
            done.voiceDeferred = true
        case .busyDeferred:
            break
        }
        uiState = done
    }

    func execute(_ action: ScreenFirmwareUpdateAction) async {
        do {
            switch action {
            case .install:
                guard uiState.canInstall else { return }
                // One tap = staging download + trigger the install workflow (including a re-check of the withdrawal window), with a single progress bar throughout.
                try await remoteFlow.stageAndStart()
            case .cancelWaiting: await coordinator.cancelWaiting()
            case .resetFailed:
                guard uiState.canResetFailure else { return }
                try await coordinator.resetFailedUpdate()
            case .refresh:
                await runCheck(resetFailure: true)
            }
        } catch {
            var value = uiState
            value.actionErrorMessage = UpdateFailureCopy.describe(error)
            uiState = value
        }
    }
}
