import Foundation
import Testing
import SlashVibeDeviceProtocols

/// Contract tests for pw_hdlc frames. Vectors are shared with the firmware side; the list is in `Tests/Fixtures/DeviceProtocols/README.md`.
@Suite
struct USBHDLCFrameCodecTests {
    struct Vector: Decodable {
        let name: String
        let address: UInt8
        let payloadHex: String
        let wireHex: String
        /// Frames marked true must be delivered; frames marked false must be dropped.
        let deliver: Bool
    }

    @Test(arguments: [
        "usb-pw-hdlc-v1-vectors.json",
        "usb-pw-hdlc-v1-screen-v6-vectors.json",
    ])
    func sharedVectorsDecodeAndReencodeByteForByte(fixture: String) throws {
        let data = try Data(contentsOf: DeviceProtocolFixturePaths.url(named: fixture))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let vectors = try decoder.decode([Vector].self, from: data)
        #expect(!vectors.isEmpty)
        for vector in vectors {
            let wire = hex(vector.wireHex)
            var decoder = USBHDLCFrameDecoder()
            let frames = decoder.append(wire)
            if vector.deliver {
                #expect(frames.count == 1, "\(vector.name)")
                let frame = try #require(frames.first, "\(vector.name)")
                #expect(frame.address.rawValue == vector.address, "\(vector.name)")
                #expect(frame.body == hex(vector.payloadHex), "\(vector.name)")
                #expect(USBHDLCFrameCodec.encode(frame) == wire, "\(vector.name)")
                #expect(decoder.rejectedFrameCount == 0, "\(vector.name)")
            } else {
                #expect(frames.isEmpty, "\(vector.name)")
                #expect(decoder.rejectedFrameCount == 1, "\(vector.name)")
            }
        }
    }

    @Test
    func framesArriveWholeAcrossEverySplitAndByteByByte() {
        let whole = USBHDLCFrameCodec.encode(
            USBHDLCFrame(address: .deviceBusiness, body: hex("7e7d0019ff")))
        var reference = USBHDLCFrameDecoder()
        let expected = reference.append(whole)

        for split in 1..<whole.count {
            var decoder = USBHDLCFrameDecoder()
            var frames = decoder.append(Data(whole.prefix(split)))
            frames += decoder.append(Data(whole.dropFirst(split)))
            #expect(frames == expected, "split at \(split)")
        }
        var byteWise = USBHDLCFrameDecoder()
        var assembled: [USBHDLCFrame] = []
        for byte in whole { assembled += byteWise.append(Data([byte])) }
        #expect(assembled == expected)
    }

    @Test
    func concatenatedFramesShareOneFlagAndAdjacentFlagsMakeNoFrame() {
        let first = USBHDLCFrame(address: .controlMessage, body: Data("A".utf8))
        let second = USBHDLCFrame(address: .debug, body: Data("B".utf8))
        var decoder = USBHDLCFrameDecoder()

        let sharedFlag = decoder.append(Data(USBHDLCFrameCodec.encode(first).dropLast()) + USBHDLCFrameCodec.encode(second))
        #expect(sharedFlag == [first, second])
        let doubledFlag = decoder.append(USBHDLCFrameCodec.encode(first) + USBHDLCFrameCodec.encode(second))
        #expect(doubledFlag == [first, second])
        #expect(decoder.rejectedFrameCount == 0)
    }

    @Test
    func corruptedFrameIsDroppedAndDecodingResumesAtTheNextBoundary() {
        let frame = USBHDLCFrame(address: .deviceBusiness, body: Data("A".utf8))
        let good = USBHDLCFrameCodec.encode(frame)
        var corruptedBody = good
        corruptedBody[3] ^= 0xFF
        var corruptedFCS = good
        // Flip bit 4: the result does not land on a flag or escape byte, and the frame boundaries stay unchanged.
        corruptedFCS[corruptedFCS.count - 2] ^= 0x10

        var decoder = USBHDLCFrameDecoder()
        #expect(decoder.append(good + corruptedBody + good + corruptedFCS + good) == [frame, frame, frame])
        #expect(decoder.rejectedFrameCount == 2)
    }

    @Test
    func oversizeAndMalformedFramesAreDroppedWithoutBlockingLaterFrames() {
        let frame = USBHDLCFrame(address: .maintenance, body: Data("ok".utf8))
        let good = USBHDLCFrameCodec.encode(frame)
        // 0x0B is the on-wire byte of address 5.
        let oversize = rawFrame(address: 0x0B, body: Data(repeating: 0, count: USBHDLCFrameCodec.maximumBodyLength + 1))
        let cases: [(String, Data)] = [
            ("exceeds body limit", oversize),
            ("unknown address", rawFrame(address: 0x0D, body: Data())),
            ("address byte lowest bit is 0", rawFrame(address: 0x02, body: Data())),
            ("control byte is not an unnumbered information frame", rawFrame(address: 0x03, body: Data(), control: 0x13)),
            ("address and FCS only", Data([0x7E, 0x03, 0, 0, 0, 0, 0x7E])),
            ("escape followed directly by end flag", Data([0x7E, 0x03, 0x03, 0x41, 0x7D, 0x7E])),
            ("escape followed directly by escape", Data([0x7E, 0x03, 0x03, 0x41, 0x7D, 0x7D, 0, 0, 0, 0, 0x7E])),
        ]
        for (label, malformed) in cases {
            var decoder = USBHDLCFrameDecoder()
            #expect(decoder.append(malformed + good) == [frame], "\(label)")
            #expect(decoder.rejectedFrameCount == 1, "\(label)")
        }
    }

    @Test
    func noiseOutsideFramesIsIgnoredAndAnUnterminatedFloodStaysSilent() {
        let frame = USBHDLCFrame(address: .controlMessage, body: Data())
        let good = USBHDLCFrameCodec.encode(frame)
        var decoder = USBHDLCFrameDecoder()
        #expect(decoder.append(Data([0x00, 0xFF, 0x7D, 0x41])).isEmpty)
        #expect(decoder.append(Data([0x7E]) + Data(repeating: 0x41, count: 8192)).isEmpty)
        #expect(decoder.append(good) == [frame])
        #expect(decoder.rejectedFrameCount == 1)
    }

    @Test
    func resetKeepsThePreviousConnectionHalfFrameOutOfTheNewOne() {
        let wire = USBHDLCFrameCodec.encode(USBHDLCFrame(address: .deviceBusiness, body: Data("new".utf8)))
        var decoder = USBHDLCFrameDecoder()
        #expect(decoder.append(Data(wire.dropLast(3))).isEmpty)

        decoder.reset()
        #expect(decoder.append(Data(wire.suffix(3)) + wire) == [
            USBHDLCFrame(address: .deviceBusiness, body: Data("new".utf8)),
        ])
        #expect(decoder.rejectedFrameCount == 0)
    }

    @Test
    func fullCapBodyRoundTripsWhenEveryBodyByteNeedsEscaping() {
        let frame = USBHDLCFrame(
            address: .deviceBusiness,
            body: Data(repeating: USBHDLCFrameCodec.flag, count: USBHDLCFrameCodec.maximumBodyLength)
        )
        let encoded = USBHDLCFrameCodec.encode(frame)
        #expect(encoded.count <= USBHDLCFrameCodec.maximumEncodedLength)
        var decoder = USBHDLCFrameDecoder()
        #expect(decoder.append(encoded) == [frame])
    }

    /// Assemble a frame from the given content, used to build invalid frames the encoder would never produce.
    private func rawFrame(address: UInt8, body: Data, control: UInt8 = USBHDLCFrameCodec.unnumberedInformationControl) -> Data {
        var content = Data([address, control])
        content.append(body)
        let fcs = CRC32.checksum(content)
        Swift.withUnsafeBytes(of: fcs.littleEndian) { content.append(contentsOf: $0) }
        var encoded = Data([USBHDLCFrameCodec.flag])
        for byte in content {
            if byte == USBHDLCFrameCodec.flag || byte == USBHDLCFrameCodec.escape {
                encoded.append(USBHDLCFrameCodec.escape)
                encoded.append(byte ^ USBHDLCFrameCodec.escapeXor)
            } else {
                encoded.append(byte)
            }
        }
        encoded.append(USBHDLCFrameCodec.flag)
        return encoded
    }

    private func hex(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map {
            UInt8(text.dropFirst($0).prefix(2), radix: 16)!
        })
    }
}
