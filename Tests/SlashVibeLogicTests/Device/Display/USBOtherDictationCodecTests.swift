import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for the Other dictation result `0x29`. Vectors are shared with the firmware side; for the manifest see `Tests/Fixtures/DeviceProtocols/README.md`.
@Suite
struct USBOtherDictationCodecTests {
    enum Source: Sendable {
        case shared
        case screenV6
    }

    struct VectorCase: Sendable {
        let name: String
        let source: Source
        let waitingID: UInt64
        let optionID: UInt64
        let round: UInt32
        let status: USBOtherDictationResult.Status
        let text: String?

        var payload: () throws -> Data {
            switch source {
            case .shared: { try USBSharedVectors.payload(named: name) }
            case .screenV6: { try USBSharedVectors.screenV6Payload(named: name) }
            }
        }
    }

    /// The turn-start acknowledgement appears only in the address 1 samples .
    @Test(arguments: [
        VectorCase(name: "other_final_text", source: .shared, waitingID: 55, optionID: 66, round: 3,
                   status: .finalText, text: "\u{79BB}\u{7EBF}"),
        VectorCase(name: "other_capture_started", source: .screenV6, waitingID: 101, optionID: 7, round: 3,
                   status: .captureStarted, text: nil),
        VectorCase(name: "other_capture_failed", source: .screenV6, waitingID: 101, optionID: 7, round: 3,
                   status: .failed, text: nil),
        VectorCase(name: "other_capture_final_text", source: .screenV6, waitingID: 101, optionID: 7, round: 3,
                   status: .finalText, text: "\u{597D}"),
    ])
    func encodingMatchesTheSharedVectors(_ vector: VectorCase) throws {
        let result = USBOtherDictationResult(
            taskID: 42, waitingID: vector.waitingID, optionID: vector.optionID,
            round: vector.round, status: vector.status, text: vector.text)
        let body = Data([USBDeviceBusinessType.otherDictationResult.rawValue]) + result.encoded()
        #expect(body == (try vector.payload()))
    }
}
