import Foundation
import SlashVibeDeviceProtocols
import Testing

/// Device Runtime IPC v1 contract tests: frame byte layout, incremental decoding, envelope JSON, handshake and directory pinning.
/// Contract authority: docs/modules/EmbeddedSystemIntegration/runtime/device-runtime-ipc-v1.md.
@Suite
struct DeviceRuntimeIPCCodecTests {

    // MARK: - Frames

    @Test
    func frameHeaderLayoutIsPinned() {
        let frame = DeviceRuntimeIPCFrame(channel: .control, kind: .message, payload: Data([0xAB, 0xCD]))
        let bytes = frame.encoded
        #expect(bytes.count == DeviceRuntimeIPCFrame.headerLength + 2)
        #expect(Array(bytes[0..<4]) == [0x02, 0x00, 0x00, 0x00], "payloadLength little-endian")
        #expect(bytes[4] == DeviceRuntimeIPCChannel.control.rawValue)
        #expect(bytes[5] == DeviceRuntimeIPCKind.message.rawValue)
        #expect(Array(bytes[6..<8]) == [0x00, 0x00], "reserved must be 0")
    }

    @Test
    func decoderEmitsFramesOnlyWhenComplete() throws {
        let first = DeviceRuntimeIPCFrame(channel: .events, kind: .message, payload: Data(repeating: 1, count: 100))
        let second = DeviceRuntimeIPCFrame(channel: .control, kind: .message, payload: Data("{}".utf8))
        var decoder = DeviceRuntimeIPCFrameDecoder()

        var emitted = try decoder.append(first.encoded.dropLast(1))
        #expect(emitted.isEmpty)
        emitted = try decoder.append(Data(first.encoded.suffix(1)) + second.encoded.prefix(3))
        #expect(emitted == [first])
        emitted = try decoder.append(Data(second.encoded.dropFirst(3)))
        #expect(emitted == [second])
    }

    @Test
    func decoderRejectsProtocolViolations() throws {
        func decode(_ bytes: [UInt8]) throws -> [DeviceRuntimeIPCFrame] {
            var decoder = DeviceRuntimeIPCFrameDecoder()
            return try decoder.append(Data(bytes))
        }

        let oversize = withUnsafeBytes(
            of: UInt32(DeviceRuntimeIPCFrame.maximumPayloadLength + 1).littleEndian
        ) { [UInt8]($0) }
        #expect(throws: DeviceRuntimeIPCFrameDecoderError.oversizePayload(DeviceRuntimeIPCFrame.maximumPayloadLength + 1)) {
            _ = try decode(oversize + [0, 0, 0, 0, 0, 0])
        }
        // Channel 2 is the audio channel number; audio no longer goes through IPC, and receiving it is a protocol violation.
        #expect(throws: DeviceRuntimeIPCFrameDecoderError.unknownChannel(2)) {
            _ = try decode([0, 0, 0, 0, 2, 0, 0, 0])
        }
        #expect(throws: DeviceRuntimeIPCFrameDecoderError.unknownKind(99)) {
            _ = try decode([0, 0, 0, 0, 0, 99, 0, 0])
        }
        #expect(throws: DeviceRuntimeIPCFrameDecoderError.reservedNotZero(1)) {
            _ = try decode([0, 0, 0, 0, 0, 0, 1, 0])
        }
    }

    // MARK: - envelope

    @Test
    func envelopeFieldNamesArePinned() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let request = DeviceRuntimeIPCRequest(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, op: "runtime.start")
        let json = String(data: try encoder.encode(request), encoding: .utf8) ?? ""
        #expect(json.contains("\"id\":\"00000000-0000-0000-0000-000000000001\""))
        #expect(json.contains("\"op\":\"runtime.start\""))

        let args = Data("{\"slot\":1}".utf8)
        let withArgs = DeviceRuntimeIPCRequest(id: UUID(), op: DeviceRuntimeIPCOp.settingsUploadSoundAsset.rawValue, args: args)
        let decodedRequest = try decoder.decode(DeviceRuntimeIPCRequest.self, from: encoder.encode(withArgs))
        #expect(decodedRequest == withArgs)

        let response = DeviceRuntimeIPCResponse.failure(
            id: withArgs.id,
            error: DeviceRuntimeIPCError(code: .domainError, domainTag: "someDomainError", detail: "ctx"))
        let decodedResponse = try decoder.decode(DeviceRuntimeIPCResponse.self, from: encoder.encode(response))
        #expect(decodedResponse == response)
        #expect(decodedResponse.error?.code == .domainError)

        let event = DeviceRuntimeIPCEventEnvelope(
            stream: DeviceRuntimeIPCStream.inboundEvents.rawValue,
            payload: Data("{}".utf8),
            dropped: 3)
        let decodedEvent = try decoder.decode(DeviceRuntimeIPCEventEnvelope.self, from: encoder.encode(event))
        #expect(decodedEvent == event)
        #expect(decodedEvent.dropped == 3)
    }

    // MARK: - Handshake and directory

    @Test
    func opAndStreamCatalogsArePinned() {
        #expect(DeviceRuntimeIPCHello.protocolVersion == 1)
        let ops = Set(DeviceRuntimeIPCOp.allCases.map(\.rawValue))
        #expect(ops == [
            "runtime.start", "runtime.stop", "runtime.sendInputCommand",
            "runtime.sendHostDisplayState", "runtime.sendUserActionResult",
            "runtime.sendOtherDictationResult", "runtime.sendRecordingState",
            "projection.currentProjectionContext", "projection.publishProjection",
            "settings.sendSettingsCommand",
            "settings.uploadSoundAsset", "settings.clearSoundAsset",
            "debug.queryRunningFirmwareHealth", "debug.queryRunningFirmwareVersion",
            "debug.sendInputCommand", "debug.inspectScreenDebug",
            "debug.readTXBattery",
            "debug.requestInputDiagnostics", "debug.requestBoardLED",
            "maintenance.acquireSession", "maintenance.inspectCurrentDevice", "maintenance.restartCurrentDevice",
            "maintenance.queryRunningFirmwareVersion", "maintenance.queryControllerUSB", "maintenance.queryMicStatus",
            "otaSession.sendRequest", "otaSession.sendDebugCommand", "otaSession.release",
            "pluginDisplay.startSession", "pluginDisplay.submitFrame",
            "pluginDisplay.stopSession",
            "cli.screenOta", "cli.screenDebug",
        ])
        let streams = Set(DeviceRuntimeIPCStream.allCases.map(\.rawValue))
        #expect(streams == [
            "connectionStates", "capabilities", "inboundEvents",
            "settingsResponses", "firmwareSessionEvents", "projectionResults",
            "inputDiagnostics", "pluginInputEvents",
            "displayChannelStates",
        ])
    }
}
