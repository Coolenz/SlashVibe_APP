import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

/// Firmware update page presentation projection: pre-stage verdict -> UI phase, Screen-offline whole-page state, install-stage takeover, and the two-stage single progress bar.
@Suite
struct DeviceFirmwareUpdatePresentationTests {
    private func remote(_ status: DeviceFirmwareRemotePlanStatus,
                        probes: DeviceFirmwareProbes? = nil,
                        stagedBytes: Int64 = 0, stagedTotalBytes: Int64 = 0) -> DeviceFirmwareRemotePlanSnapshot {
        var value = DeviceFirmwareRemotePlanSnapshot()
        value.status = status
        value.probes = probes
        value.stagedBytes = stagedBytes
        value.stagedTotalBytes = stagedTotalBytes
        return value
    }

    private let screenOnline = DeviceFirmwareProbes(
        p4: .connected(P4FirmwareVersion(major: 1, minor: 2, patch: 0)), tx: .connected(nil), rx: .notConnected)

    // MARK: Pre-stage

    /// Unchecked stays unchecked while the service is ready; when the service is not up, the whole page is unavailable.
    @Test(arguments: [true, false])
    func notCheckedDependsOnServicesBeingActive(servicesActive: Bool) {
        let phase = DeviceFirmwarePresentation.project(
            remote: remote(.notChecked), workflow: .init(), isChecking: false, servicesActive: servicesActive)
        let expected: FirmwareUpdatePresentationPhase = servicesActive ? .notChecked : .unavailable
        #expect(phase == expected)
    }

    @Test(arguments: [
        (DeviceFirmwareRemotePlanStatus.manifestUnavailable, FirmwareUpdatePresentationPhase.unavailable),
        (.upToDate, .upToDate),
        (.requiresAppUpdate(minAppVersion: "0.4.0"), .requiresAppUpdate(minAppVersion: "0.4.0")),
        (.update(setID: "s1", targets: [.p4]), .available),
        (.staged, .available),
        (.staging, .staging),
        (.failed(description: "offline", retryable: true), .stagingFailed(description: "offline", retryable: true)),
    ])
    func planStatusMapping(input: DeviceFirmwareRemotePlanStatus, expected: FirmwareUpdatePresentationPhase) {
        let phase = DeviceFirmwarePresentation.project(
            remote: remote(input, probes: screenOnline), workflow: .init(), isChecking: false, servicesActive: true)
        #expect(phase == expected)
    }

    /// Screen offline is the only whole-page state and overrides the verdict presentation of upToDate / update / staged;
    /// Upgrading the App and a staging failure each have a more specific next step, and are not overridden by the whole-page disconnected state;
    /// never actually read (probes == nil) does not count as offline.
    @Test(arguments: [
        (DeviceFirmwareRemotePlanStatus.upToDate, FirmwareUpdatePresentationPhase.deviceNotConnected),
        (.update(setID: "s1", targets: [.tx]), .deviceNotConnected),
        (.staged, .deviceNotConnected),
        (.requiresAppUpdate(minAppVersion: "0.4.0"), .requiresAppUpdate(minAppVersion: "0.4.0")),
        (.failed(description: "offline", retryable: true), .stagingFailed(description: "offline", retryable: true)),
    ])
    func screenOfflineOverridesAdjudication(
        status: DeviceFirmwareRemotePlanStatus, expected: FirmwareUpdatePresentationPhase
    ) {
        let offline = DeviceFirmwarePresentation.project(
            remote: remote(status, probes: .screenOffline), workflow: .init(), isChecking: false, servicesActive: true)
        #expect(offline == expected)
        if expected == .deviceNotConnected {
            let notProbed = DeviceFirmwarePresentation.project(
                remote: remote(status), workflow: .init(), isChecking: false, servicesActive: true)
            #expect(notProbed != .deviceNotConnected)
        }
    }

    // MARK: Install-stage takeover

    @Test(arguments: [
        (DeviceFirmwareWorkflowPhase.preparing, FirmwareUpdatePresentationPhase.preparing, false),
        (.waitingForController, .waitingForController, false),
        (.installing, .preparing, false), // currentUpdate missing → preparing
        (.installing, .installing, true), // transfer in progress this period → installing
        (.succeeded, .succeeded, false),
        (.failed, .failed, false),
        (.outcomeUnknown, .pendingRestart, false),
    ])
    func workflowPhaseTakesOver(
        input: DeviceFirmwareWorkflowPhase,
        expected: FirmwareUpdatePresentationPhase,
        transferringCurrentUpdate: Bool
    ) {
        var workflow = DeviceFirmwareWorkflowSnapshot()
        workflow.phase = input
        if transferringCurrentUpdate {
            workflow.currentUpdate = .init(target: .p4, phase: .transferring)
        }
        let phase = DeviceFirmwarePresentation.project(
            remote: remote(.update(setID: "s1", targets: [.p4])), workflow: workflow,
            isChecking: transferringCurrentUpdate, servicesActive: true)
        #expect(phase == expected)
    }

    /// An undecided intent (requiresReconciliation) is not a failure: an observation timeout waiting for the device to restart,
    /// and an unknown commit result mid-install, are both projected as pendingRestart; the failure page is kept only for explicit negative conclusions.
    @Test func reconciliationPendingOutcomeNeverProjectsAsFailed() {
        var workflow = DeviceFirmwareWorkflowSnapshot()
        workflow.phase = .installing
        var update = DeviceFirmwareUpdateSnapshot(target: .p4, phase: .outcomeUnknown)
        update.failure = .init(
            description: ScreenFirmwareActivationError.activationAwaitingRestart(
                targetPartition: "ota_0"
            ).localizedDescription,
            requiresReconciliation: true,
            diagnostic: "ScreenFirmwareActivationError.activationAwaitingRestart(targetPartition: \"ota_0\")")
        workflow.currentUpdate = update
        #expect(DeviceFirmwarePresentation.project(
            remote: remote(.update(setID: "s1", targets: [.p4])), workflow: workflow,
            isChecking: false, servicesActive: true) == .pendingRestart)

        var handedOff = workflow
        handedOff.phase = .outcomeUnknown
        handedOff.failure = .init(
            description: "not confirmed", requiresReconciliation: true,
            diagnostic: "ScreenFirmwareActivationError.activationAwaitingRestart(targetPartition: \"ota_0\")")
        handedOff.currentUpdate?.phase = .failed
        handedOff.currentUpdate?.failure = nil
        #expect(DeviceFirmwarePresentation.project(
            remote: remote(.update(setID: "s1", targets: [.p4])), workflow: handedOff,
            isChecking: false, servicesActive: true) == .pendingRestart)
    }

    // MARK: Progress bar continuity

    /// Staged download spans 0...0.5, and install continues smoothly from unifiedProgress (0.5...1.0) without double-scaling to 0.75;
    /// unknown package weights fall back to completed target counts across 0.5...1.0.
    @Test func installProgressContinuesFromStagingHalfWithoutJumping() {
        let stagingHalf = DeviceFirmwarePresentation.progress(
            remote: remote(.staging, stagedBytes: 50, stagedTotalBytes: 100),
            workflow: .init(), phase: .staging)
        #expect(stagingHalf == 0.25)

        let stagingDone = DeviceFirmwarePresentation.progress(
            remote: remote(.staging, stagedBytes: 100, stagedTotalBytes: 100),
            workflow: .init(), phase: .staging)
        #expect(stagingDone == 0.5)

        var workflow = DeviceFirmwareWorkflowSnapshot()
        workflow.phase = .installing
        workflow.plannedTargets = [.p4]
        workflow.currentTarget = .p4
        workflow.packageByteWeights = [.p4: 100]
        workflow.downloadedBytesByTarget = [.p4: 100]
        workflow.currentUpdate = .init(target: .p4, phase: .transferring)
        workflow.currentUpdate?.progress = .init(completedByteCount: 0, totalByteCount: 100)
        #expect(DeviceFirmwarePresentation.progress(
            remote: remote(.staged), workflow: workflow, phase: .installing) == 0.5)

        workflow.currentUpdate?.progress = .init(completedByteCount: 50, totalByteCount: 100)
        #expect(DeviceFirmwarePresentation.progress(
            remote: remote(.staged), workflow: workflow, phase: .installing) == 0.75)

        workflow.completedTargets = [.p4]
        workflow.currentUpdate?.phase = .confirming
        #expect(DeviceFirmwarePresentation.progress(
            remote: remote(.staged), workflow: workflow, phase: .verifying) == 1.0)

        var fallback = DeviceFirmwareWorkflowSnapshot()
        fallback.phase = .installing
        fallback.plannedTargets = [.tx, .rx]
        fallback.completedTargets = [.tx]
        #expect(DeviceFirmwarePresentation.progress(
            remote: remote(.staged), workflow: fallback, phase: .installing) == 0.75)
    }
}
