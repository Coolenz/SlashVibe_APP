import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for user action `0x1d` and operation result `0x28`. Vectors are shared with the firmware side; for the list see `Tests/Fixtures/DeviceProtocols/README.md`.
@Suite
struct USBUserActionCodecTests {
    typealias Kind = USBUserAction.Kind

    /// Builds one user action body frame; `trailing` is the bytes after the fixed header.
    private static func action(
        _ kind: Kind, operation: UInt32 = 7, task: UInt64 = 42, snapshot: UInt64 = 2, trailing: [UInt8] = []
    ) -> Data {
        var body = Data([USBDeviceBusinessType.userAction.rawValue, kind.rawValue])
        body.append(USBBinaryCodec.uint32(operation))
        body.append(USBBinaryCodec.uint64(task))
        body.append(USBBinaryCodec.uint64(snapshot))
        body.append(contentsOf: trailing)
        return body
    }

    private static func waiting(_ id: UInt64) -> [UInt8] { [UInt8](USBBinaryCodec.uint64(id)) }

    @Test
    func sharedVectorsDecodeToTheirFields() throws {
        let open = try #require(USBUserAction(body: try USBSharedVectors.payload(named: "open_task42")))
        #expect(open.kind == .openHostSession && open.operationNumber == 7)
        #expect(open.taskID == 42 && open.viewedSnapshotNumber == 2 && open.waitingID == nil)

        // Submit carries the question number and an option bitmap, go-back carries the question number; the fixed header is the same for every action.
        let submit = try #require(USBUserAction(body: try USBSharedVectors.payload(named: "submit_choices_a_c")))
        #expect(submit.kind == .submitWaitingOption && submit.operationNumber == 8)
        #expect(submit.taskID == 42 && submit.viewedSnapshotNumber == 2 && submit.waitingID == 55)
        #expect(submit.choices == 0x05 && submit.dictationRound == nil)
        let previous = try #require(USBUserAction(body: try USBSharedVectors.payload(named: "previous_waiting_question")))
        #expect(previous.kind == .previousQuestion && previous.operationNumber == 10)
        #expect(previous.taskID == 42 && previous.viewedSnapshotNumber == 4 && previous.waitingID == 55)
    }

    @Test
    func openAndReturnBecomeInboundActionsAndTheOthersHaveNone() throws {
        let open = try #require(USBUserAction(body: Self.action(.openHostSession)))
        #expect(open.interaction == ScreenSemanticInteractionAction(
            kind: .openHostSession, taskID: 42, snapshotSequence: 2, operationNumber: 7))

        // Open the Mac input box for the specified question: the question number follows the fixed header.
        let question = try #require(USBUserAction(body: Self.action(.openHostSession, trailing: Self.waiting(55))))
        #expect(question.interaction == ScreenSemanticInteractionAction(
            kind: .openHostSession, taskID: 42, snapshotSequence: 2, waitingID: 55, operationNumber: 7))

        // Return reuses the operation number of the operation that opened it.
        let returned = try #require(USBUserAction(body: Self.action(.returnHostSession, operation: 7)))
        #expect(returned.interaction?.kind == .returnHostSession)
        #expect(returned.interaction?.operationNumber == 7)

        // Submit carries the checked bitmap, and when Other is selected it also carries the dictation round.
        let submit = try #require(USBUserAction(body: Self.action(
            .submitWaitingOption, operation: 8, trailing: Self.waiting(55) + [0x05]))?.interaction)
        #expect(submit == ScreenSemanticInteractionAction(
            kind: .submitWaitingOption, taskID: 42, snapshotSequence: 2,
            waitingID: 55, choices: 0x05, operationNumber: 8))
        let other = try #require(USBUserAction(body: Self.action(
            .submitWaitingOption,
            trailing: Self.waiting(55) + [0x25] + [UInt8](USBBinaryCodec.uint32(19))))?.interaction)
        #expect(other.choices == 0x25 && other.dictationRound == 19)

        // Go-back carries the current question number.
        let previous = try #require(USBUserAction(body: Self.action(
            .previousQuestion, operation: 10, trailing: Self.waiting(55)))?.interaction)
        #expect(previous == ScreenSemanticInteractionAction(
            kind: .previousQuestion, taskID: 42, snapshotSequence: 2,
            waitingID: 55, operationNumber: 10))
    }

    @Test
    func actionsThatDoNotAddUpAreRejected() {
        func rejected(_ body: Data) -> Bool { USBUserAction(body: body) == nil }
        // Operation number, task, and seen snapshot number are all nonzero.
        #expect(rejected(Self.action(.openHostSession, operation: 0)))
        #expect(rejected(Self.action(.openHostSession, task: 0)))
        #expect(rejected(Self.action(.openHostSession, snapshot: 0)))
        // Each action only accepts its own length: open is 22 or 30 bytes, return carries no question number.
        #expect(rejected(Self.action(.openHostSession, trailing: [1])))
        #expect(rejected(Self.action(.returnHostSession, trailing: Self.waiting(55))))
        #expect(rejected(Self.action(.previousQuestion)))
        #expect(rejected(Self.action(.submitWaitingOption, trailing: Self.waiting(55) + [0x05, 0])))
        // The bitmap has at least one bit, and the appended round is nonzero.
        #expect(rejected(Self.action(.submitWaitingOption, trailing: Self.waiting(55) + [0])))
        #expect(rejected(Self.action(
            .submitWaitingOption, trailing: Self.waiting(55) + [0x05] + [0, 0, 0, 0])))
        // The question number is nonzero.
        #expect(rejected(Self.action(.openHostSession, trailing: [UInt8](repeating: 0, count: 8))))
        // An unknown action number, or a wrong type number.
        var unknown = Self.action(.openHostSession)
        unknown[1] = 5
        #expect(rejected(unknown))
        var mistyped = Self.action(.openHostSession)
        mistyped[0] = 0x1a
        #expect(rejected(mistyped))
    }

    @Test
    func theResultCarriesTheOriginalActionAndMatchesTheSharedVector() throws {
        let taken = USBUserActionResult(kind: .openHostSession, operationNumber: 7, taskID: 42, outcome: .succeeded)
        let body = Data([USBDeviceBusinessType.userActionResult.rawValue]) + taken.encoded()
        #expect(body == (try USBSharedVectors.payload(named: "task42_taken")))

        var failed = USBUserActionResult(kind: .openHostSession, operationNumber: 7, taskID: 42, outcome: .failed).encoded()
        #expect(failed.count == USBUserActionResult.payloadLength && failed.last == 0)
        failed[13] = 1
        #expect(failed == taken.encoded())
    }
}
