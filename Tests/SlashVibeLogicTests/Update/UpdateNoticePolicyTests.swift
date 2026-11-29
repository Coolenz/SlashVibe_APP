import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

/// Notice ruling: gives a candidate only in the "new version just became available" phase; the identity key is distinguished by app version / firmware
/// setID, used to deduplicate the ignore memory for "prompt once per version".
@Suite
struct UpdateNoticePolicyTests {

    @Test
    func appAvailableYieldsVersionIdentity() {
        let notice = UpdateNoticePolicy.evaluate(
            badge: .app,
            softwarePhase: .available,
            availableVersion: "0.3.17",
            remoteStatus: .notChecked)
        #expect(notice == UpdateBadgeNotice(kind: .app, identity: "app:0.3.17", versionText: "0.3.17"))
    }

    @Test
    func firmwareUpdatePlanYieldsSetIdentity() {
        let notice = UpdateNoticePolicy.evaluate(
            badge: .firmware,
            softwarePhase: .idle,
            availableVersion: "",
            remoteStatus: .update(setID: "202611A", targets: [.p4]))
        #expect(notice == UpdateBadgeNotice(kind: .firmware, identity: "firmware:202611A", versionText: ""))
    }

}
