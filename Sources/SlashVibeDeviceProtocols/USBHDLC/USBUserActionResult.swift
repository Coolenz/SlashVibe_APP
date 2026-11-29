import Foundation

/// Address 1 `0x28` action result: the host's explicit result for one user action, with no ACK.
/// For opening a session, takeover success is 1 and failure is 0; failure of a submission or going back is 0, and a dictation round referenced by the submission that is no longer available is 2.
/// A return needs no result; a successful answer is presented by the snapshot.
/// Firmware: `interaction_result` in `components/sv_hostlink/src/session/slashvibe_hostlink.c`.
public struct USBUserActionResult: Sendable, Equatable, Codable {
    public enum Outcome: UInt8, Sendable, Equatable, Codable {
        case failed = 0
        case succeeded = 1
        /// The Other dictation round referenced by the submission is no longer available; the device stays on this question and asks for dictation again.
        case staleDictationRound = 2
    }

    /// The original action, original action number, task number and result after the type. The type byte is prepended by the transport when it writes out.
    public static let payloadLength = 14

    public let kind: USBUserAction.Kind
    public let operationNumber: UInt32
    public let taskID: UInt64
    public let outcome: Outcome

    public init(kind: USBUserAction.Kind, operationNumber: UInt32, taskID: UInt64, outcome: Outcome) {
        precondition(operationNumber != 0)
        precondition(taskID != 0)
        self.kind = kind
        self.operationNumber = operationNumber
        self.taskID = taskID
        self.outcome = outcome
    }

    public func encoded() -> Data {
        var payload = Data([kind.rawValue])
        payload.append(USBBinaryCodec.uint32(operationNumber))
        payload.append(USBBinaryCodec.uint64(taskID))
        payload.append(outcome.rawValue)
        return payload
    }
}
