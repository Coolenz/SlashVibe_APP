import Foundation
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing

/// `CodexIPCFrameCodec`: ChatGPT.app IPCRouter's 4-byte little-endian length prefix + JSON frame.
/// The wire format is confirmed by the app.asar implementation and verified on a real device.
@Suite struct CodexIPCFrameCodecTests {

    @Test func encodePrefixesLittleEndianLength() throws {
        let frame = try #require(CodexIPCFrameCodec.encode(["a": 1, "b": "x"]))
        #expect(frame.count > 4)
        let header = [UInt8](frame.prefix(4))
        let length = UInt32(frame.count - 4)
        #expect(header[0] == UInt8(length & 0xFF))
        #expect(header[1] == UInt8((length >> 8) & 0xFF))
        #expect(header[2] == UInt8((length >> 16) & 0xFF))
        #expect(header[3] == UInt8((length >> 24) & 0xFF))

        let payload = String(data: frame.suffix(frame.count - 4), encoding: .utf8)
        #expect(try #require(payload).contains("\"a\":1"))
    }

    @Test func encodeRejectsNonSerializableObject() {
        #expect(CodexIPCFrameCodec.encode(["bad": Date()]) == nil)
    }

    /// Frame boundary: wait without consuming when only the length header is present; consecutive frames drain one by one, and drain returns nil afterwards.
    /// Row = number of frames arriving consecutively in the same read.
    @Test(arguments: [1, 2])
    func popFrameWaitsForCompletePayloadAndDrainsEachFrame(frameCount: Int) throws {
        let frames = try (0..<frameCount).map { index in
            try #require(CodexIPCFrameCodec.encode(["n": index]))
        }

        // Incomplete payload: only the 4-byte length header in the buffer → return nil and consume nothing.
        var buffer = Data(frames[0].prefix(4))
        let incomplete = try CodexIPCFrameCodec.popFrame(from: &buffer)
        #expect(incomplete == nil)
        #expect(buffer.count == 4)

        // Complete the first frame, append later frames: one payload per frame, in arrival order.
        buffer.append(contentsOf: frames[0].suffix(from: 4))
        for frame in frames.dropFirst() { buffer.append(frame) }
        for (index, frame) in frames.enumerated() {
            let maybePayload = try CodexIPCFrameCodec.popFrame(from: &buffer)
            let payload = try #require(maybePayload)
            #expect(payload == Data(frame.suffix(from: 4)))
            let object = try #require(
                try JSONSerialization.jsonObject(with: payload) as? [String: Any]
            )
            #expect(object["n"] as? Int == index)
        }
        let drained = try CodexIPCFrameCodec.popFrame(from: &buffer)
        #expect(drained == nil)
        #expect(buffer.isEmpty)
    }

    @Test func popFrameRejectsOversizedLength() {
        var buffer = Data([0xFF, 0xFF, 0xFF, 0xFF])
        expectFrameError(.invalidLength(0xFFFF_FFFF)) {
            _ = try CodexIPCFrameCodec.popFrame(from: &buffer)
        }
    }

    /// popFrame with typed throws is incompatible with the #expect(throws:) macro, so assert with do/catch.
    private func expectFrameError(
        _ expected: CodexIPCFrameCodec.FrameError,
        _ body: () throws -> Void
    ) {
        do {
            try body()
            Issue.record("expected \(expected), but no error was thrown")
        } catch let error as CodexIPCFrameCodec.FrameError {
            #expect(error == expected)
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }
}
