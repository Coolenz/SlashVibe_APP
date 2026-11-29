import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for input state `0x19` and navigation change `0x1a`. Vectors are shared with the firmware side; the list is in `Tests/Fixtures/DeviceProtocols/README.md`.
@Suite
struct USBInputCodecTests {
    private static func target(_ taskID: UInt64, _ snapshotNumber: UInt64) -> USBInputReport.Target {
        USBInputReport.Target(taskID: taskID, snapshotNumber: snapshotNumber)
    }

    @Test
    func keyPressWithTwoTargetsMatchesTheSharedVector() throws {
        let report = try #require(USBInputReport(body: try USBSharedVectors.payload(named: "input_key1_and_scroll_two_targets")))
        #expect(report.kind == .change && report.pageKnown)
        #expect(report.keys == .key1 && report.pressed == .key1 && report.targeted == .key1)
        #expect(report.direction == .up)
        #expect(report.hostScroll == .up)
        #expect(report.sampleMilliseconds == 100)
        #expect(report.keyTarget == Self.target(42, 2))
        // The key target and the scroll target can point to different tasks; each reads its own target segment.
        #expect(report.scrollTarget == Self.target(43, 2))
        #expect(report.otherCandidate == nil)
    }

    @Test
    func otherCandidateFollowsTheKeyTarget() throws {
        let report = try #require(USBInputReport(body: try USBSharedVectors.payload(named: "other_key1_down")))
        #expect(report.kind == .change && report.pageKnown)
        #expect(report.keys == .key1 && report.pressed == .key1 && report.targeted == .key1)
        #expect(report.direction == .center && report.hostScroll == .none)
        #expect(report.keyTarget == Self.target(42, 2))
        #expect(report.otherCandidate == .init(waitingID: 55, optionID: 66, round: 3))
    }

    @Test
    func plainChangeCarriesOnlyTheHeader() throws {
        var body = Data([0x19, 0x00, 0x02, 0x02, 0x00, 0x39, 0x05, 0x00, 0x00])
        // KEY2 pressed, joystick back to center, page context unknown.
        let report = try #require(USBInputReport(body: body))
        #expect(report.kind == .change && !report.pageKnown)
        #expect(report.keys == .key2 && report.pressed == .key2 && report.targeted.isEmpty)
        #expect(report.direction == .center && report.keyTarget == nil && report.scrollTarget == nil)
        #expect(report.sampleMilliseconds == 1337)
        // One extra byte means it is not this report.
        body.append(0)
        #expect(USBInputReport(body: body) == nil)
    }

    @Test
    func baselineAndSourceLostCarryNoNewInput() throws {
        let baseline = try #require(USBInputReport(body: Data([0x19, 0x01, 0x02, 0x00, 0x00, 0, 0, 0, 0])))
        #expect(baseline.kind == .baseline && !baseline.pageKnown)
        #expect(baseline.keys == .key2 && baseline.direction == .center)
        let lost = try #require(USBInputReport(body: Data([0x19, 0x02, 0x00, 0x00, 0x00, 0, 0, 0, 0])))
        #expect(lost.kind == .sourceLost && lost.keys.isEmpty && lost.direction == .center)
    }

    @Test
    func reportsThatDoNotAddUpAreRejected() {
        func rejected(_ bytes: [UInt8]) -> Bool { USBInputReport(body: Data(bytes)) == nil }
        // Baseline carrying a new key; source-invalid carrying a key; source-invalid carrying scroll.
        #expect(rejected([0x19, 0x01, 0x00, 0x01, 0x00, 0, 0, 0, 0]))
        #expect(rejected([0x19, 0x02, 0x01, 0x00, 0x00, 0, 0, 0, 0]))
        #expect(rejected([0x19, 0x02, 0x00, 0x00, 0x01, 0, 0, 0, 0]))
        // A key with a target but no target segment; a non-zero scroll direction but no scroll target.
        #expect(rejected([0x19, 0x00, 0x01, 0x11, 0x00, 0, 0, 0, 0]))
        #expect(rejected([0x19, 0x00, 0x30, 0x00, 0x02, 0, 0, 0, 0]))
        // An Other candidate must follow a targeted KEY1.
        #expect(rejected([0x19, 0x08, 0x01, 0x01, 0x00, 0, 0, 0, 0]
            + [UInt8](repeating: 0, count: 20)))
        // Reserved bits, unknown categories, joystick direction and scroll direction.
        #expect(rejected([0x19, 0x10, 0x00, 0x00, 0x00, 0, 0, 0, 0]))
        #expect(rejected([0x19, 0x03, 0x00, 0x00, 0x00, 0, 0, 0, 0]))
        #expect(rejected([0x19, 0x00, 0x50, 0x00, 0x00, 0, 0, 0, 0]))
        #expect(rejected([0x19, 0x00, 0x00, 0x00, 0x03, 0, 0, 0, 0]))
        // Wrong type number, or not even enough for the fixed part.
        #expect(rejected([0x18, 0x00, 0x00, 0x00, 0x00, 0, 0, 0, 0]))
        #expect(rejected([0x19, 0x00, 0x00, 0x00, 0x00, 0, 0, 0]))
    }

    private static func navigationBody(_ page: UInt8, task: UInt64, snapshot: UInt64) -> Data {
        var body = Data([USBDeviceBusinessType.navigationChange.rawValue, page])
        body.append(USBBinaryCodec.uint64(task))
        body.append(USBBinaryCodec.uint64(snapshot))
        return body
    }

    @Test
    func navigationChangeCarriesThePageAndTheDetailTask() throws {
        let detail = try #require(USBNavigationChange(body: Self.navigationBody(1, task: 42, snapshot: 9)))
        #expect(detail.page == .detail && detail.detailTaskID == 42 && detail.viewedSnapshotNumber == 9)
        #expect(detail.state == DisplayNavigationState(page: .detail, detailTaskID: 42, viewedSnapshotNumber: 9))
        let list = try #require(USBNavigationChange(body: Self.navigationBody(0, task: 0, snapshot: 0)))
        #expect(list.page == .list)
        #expect(list.state == DisplayNavigationState(page: .list))
    }

    @Test
    func navigationChangeRequiresIDsOnlyOnTheDetailPage() {
        func accepted(_ page: UInt8, task: UInt64, snapshot: UInt64) -> Bool {
            USBNavigationChange(body: Self.navigationBody(page, task: task, snapshot: snapshot)) != nil
        }
        // The detail page must carry a task and a snapshot; the other pages have both as zero; page numbers are only 0 to 4.
        #expect(!accepted(1, task: 0, snapshot: 9))
        #expect(!accepted(1, task: 42, snapshot: 0))
        #expect(!accepted(2, task: 42, snapshot: 0))
        #expect(accepted(4, task: 0, snapshot: 0))
        #expect(!accepted(5, task: 0, snapshot: 0))
        #expect(USBNavigationChange(body: Self.navigationBody(0, task: 0, snapshot: 0).dropLast()) == nil)
    }
}
