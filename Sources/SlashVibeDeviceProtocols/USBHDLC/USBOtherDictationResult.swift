import Foundation

/// Address 1 `0x29` Other dictation result: the host sends the final transcription of inline dictation back to the device, once only, with no ACK.
/// Status 2 confirms the round has started, 0 means failure, and 1 carries 1-1024 bytes of final text. The device only accepts terminal states that are confirmed and still match the target.
/// Firmware: `components/sv_hostlink/src/input/input_report.c`.
public struct USBOtherDictationResult: Sendable, Equatable, Codable {
    public enum Status: UInt8, Sendable, Equatable, Codable {
        case failed = 0
        case finalText = 1
        case captureStarted = 2
    }

    /// The fixed body after the type byte: three identifiers, the round and the status.
    public static let headerLength = 29
    public static let maximumTextBytes = 1024

    public let taskID: UInt64
    public let waitingID: UInt64
    public let optionID: UInt64
    public let round: UInt32
    public let status: Status
    public let text: String?

    public init(
        taskID: UInt64,
        waitingID: UInt64,
        optionID: UInt64,
        round: UInt32,
        status: Status,
        text: String? = nil
    ) {
        precondition(taskID != 0 && waitingID != 0 && optionID != 0, "The three identifiers of an Other dictation result are non-zero")
        precondition(round != 0, "The round of an Other dictation result is non-zero")
        switch status {
        case .finalText:
            precondition(text != nil, "A success result must carry the final text")
        case .failed, .captureStarted:
            precondition(text == nil, "Failure and round-start confirmation carry no text")
        }
        self.taskID = taskID
        self.waitingID = waitingID
        self.optionID = optionID
        self.round = round
        self.status = status
        self.text = text
    }

    /// The body after the type byte; the type byte is prepended by the transport when it writes out.
    public func encoded() -> Data {
        var data = USBBinaryCodec.uint64(taskID)
        data.append(USBBinaryCodec.uint64(waitingID))
        data.append(USBBinaryCodec.uint64(optionID))
        data.append(USBBinaryCodec.uint32(round))
        data.append(status.rawValue)
        if let text {
            // The device rejects text containing NUL; a NUL in dictation text can only come from abnormal input.
            let bytes = Data(text.replacingOccurrences(of: "\u{0}", with: "").utf8)
            precondition(
                (1...Self.maximumTextBytes).contains(bytes.count),
                "Other dictation text is 1 to \(Self.maximumTextBytes) bytes")
            data.append(bytes)
        }
        return data
    }
}
