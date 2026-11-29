import Foundation

/// Address 1 `0x1d` user action: the device hands a decision the user made on the screen to the host for execution, once only, with no ACK.
/// The result is reported by the host with `USBUserActionResult`. The action number is the device Dashboard's intent sequence number, non-zero;
/// duplicates on the same connection are identified by action and action number, and the return reuses the action number of the one that opened it.
/// Firmware: `components/sv_hostlink/src/input/slashvibe_hostlink_interaction_action.c`,
/// function `slashvibe_hostlink_interaction_action_encode_payload`.
public struct USBUserAction: Sendable, Equatable {
    public enum Kind: UInt8, Sendable, Equatable, Codable {
        case submitWaitingOption = 1
        case openHostSession = 2
        case returnHostSession = 3
        case previousQuestion = 4
    }

    /// Type, action, action number, task number and seen snapshot number.
    public static let headerLength = 22
    /// Appended question number.
    static let waitingLength = 8
    /// Appended option bitmap of a submission.
    static let choicesLength = 1
    /// Appended round when the submission references a dictation round.
    static let roundLength = 4

    public let kind: Kind
    public let operationNumber: UInt32
    public let taskID: UInt64
    public let viewedSnapshotNumber: UInt64
    /// Question number for submit, open a specific question and go back to the previous question; opening and returning from a plain detail have no question number.
    public let waitingID: UInt64?
    /// Answer bitmap checked at submission, bits 0-5 correspond to the send order of the current options; other actions have none.
    public let choices: UInt8?
    /// Dictation round carried when the submission selects Other; nil otherwise.
    public let dictationRound: UInt32?

    /// Parses the body of one user action frame on address 1. Returns nil when the correspondence among type, action, length or fields does not match.
    public init?(body: Data) {
        let body = Data(body)
        guard body.first == USBDeviceBusinessType.userAction.rawValue,
              body.count >= Self.headerLength,
              let kind = Kind(rawValue: body[1]),
              let operationNumber = USBBinaryCodec.readUInt32(body, offset: 2),
              let taskID = USBBinaryCodec.readUInt64(body, offset: 6),
              let viewedSnapshotNumber = USBBinaryCodec.readUInt64(body, offset: 14),
              operationNumber != 0, taskID != 0, viewedSnapshotNumber != 0 else { return nil }
        let trailing = body.count - Self.headerLength
        let hasWaiting: Bool
        switch kind {
        case .submitWaitingOption:
            hasWaiting = true
            guard trailing == Self.waitingLength + Self.choicesLength
                    || trailing == Self.waitingLength + Self.choicesLength + Self.roundLength else { return nil }
        case .openHostSession:
            hasWaiting = trailing == Self.waitingLength
            guard hasWaiting || trailing == 0 else { return nil }
        case .returnHostSession:
            hasWaiting = false
            guard trailing == 0 else { return nil }
        case .previousQuestion:
            hasWaiting = true
            guard trailing == Self.waitingLength else { return nil }
        }
        var waitingID: UInt64?
        if hasWaiting {
            guard let id = USBBinaryCodec.readUInt64(body, offset: Self.headerLength), id != 0 else { return nil }
            waitingID = id
        }
        var choices: UInt8?
        var dictationRound: UInt32?
        if kind == .submitWaitingOption {
            // The contract requires at least one bit set; only when Other is selected is the displayed dictation round appended.
            let bitmap = body[Self.headerLength + Self.waitingLength]
            guard bitmap != 0 else { return nil }
            choices = bitmap
            if trailing == Self.waitingLength + Self.choicesLength + Self.roundLength {
                guard let round = USBBinaryCodec.readUInt32(
                    body, offset: Self.headerLength + Self.waitingLength + Self.choicesLength),
                    round != 0 else { return nil }
                dictationRound = round
            }
        }
        self.kind = kind
        self.operationNumber = operationNumber
        self.taskID = taskID
        self.viewedSnapshotNumber = viewedSnapshotNumber
        self.waitingID = waitingID
        self.choices = choices
        self.dictationRound = dictationRound
    }

    /// The inbound action corresponding to a user action. A submission carries the checked bitmap and an optional dictation round, and going back to the previous question carries the question number.
    public var interaction: ScreenSemanticInteractionAction? {
        switch kind {
        case .openHostSession, .returnHostSession:
            return ScreenSemanticInteractionAction(
                kind: kind == .openHostSession ? .openHostSession : .returnHostSession,
                taskID: taskID,
                snapshotSequence: viewedSnapshotNumber,
                waitingID: waitingID ?? 0,
                operationNumber: operationNumber)
        case .submitWaitingOption:
            guard let choices, let waitingID else { return nil }
            return ScreenSemanticInteractionAction(
                kind: .submitWaitingOption,
                taskID: taskID,
                snapshotSequence: viewedSnapshotNumber,
                waitingID: waitingID,
                choices: choices,
                dictationRound: dictationRound,
                operationNumber: operationNumber)
        case .previousQuestion:
            guard let waitingID else { return nil }
            return ScreenSemanticInteractionAction(
                kind: .previousQuestion,
                taskID: taskID,
                snapshotSequence: viewedSnapshotNumber,
                waitingID: waitingID,
                operationNumber: operationNumber)
        }
    }
}
