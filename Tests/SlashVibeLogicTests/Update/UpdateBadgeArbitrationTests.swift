import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

/// Badge arbitration: app takes priority; firmware badge is off while the app is incomplete; the whole badge is off when the service is not active.
@Suite
struct UpdateBadgeArbitrationTests {
    private let updateStatus = DeviceFirmwareRemotePlanStatus.update(setID: "s1", targets: [.p4])

    @Test func inactiveServicesYieldNoBadge() {
        let badge = UpdateBadgeArbitration.evaluate(
            servicesActive: false, softwarePhase: .available,
            remoteStatus: updateStatus, workflowWorking: false)
        #expect(badge == nil)
    }

    @Test(arguments: [SoftwareUpdatePhase.available, .downloading, .readyToInstall])
    func appOccupyingPhasesWinOverFirmware(phase: SoftwareUpdatePhase) {
        let badge = UpdateBadgeArbitration.evaluate(
            servicesActive: true, softwarePhase: phase,
            remoteStatus: updateStatus, workflowWorking: true)
        #expect(badge == .app)
    }

    @Test func noBadgeWhenNothingPending() {
        let badge = UpdateBadgeArbitration.evaluate(
            servicesActive: true, softwarePhase: .upToDate,
            remoteStatus: .upToDate, workflowWorking: false)
        #expect(badge == nil)
    }

}
