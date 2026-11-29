import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for recording state `0x2A`. Vectors are shared with the firmware side; for the list see `Tests/Fixtures/DeviceProtocols/README.md`.
@Suite
struct USBRecordingStateCodecTests {
    struct VectorCase: Sendable {
        let name: String
        let phase: USBRecordingState.Phase
    }

    @Test(arguments: [
        VectorCase(name: "recording_started", phase: .started),
        VectorCase(name: "recording_stopped", phase: .stopped),
    ])
    func encodingMatchesTheSharedVectors(_ vector: VectorCase) throws {
        let state = USBRecordingState(phase: vector.phase, round: 42)
        let body = Data([USBDeviceBusinessType.recordingState.rawValue]) + state.encoded()
        #expect(body == (try USBSharedVectors.screenV6Payload(named: vector.name)))
    }
}
