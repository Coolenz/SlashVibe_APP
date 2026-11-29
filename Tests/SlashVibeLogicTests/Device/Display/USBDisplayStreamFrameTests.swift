import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing

/// The 16-byte header of a whole-screen image on the Vendor interface.
@Suite
struct USBDisplayStreamFrameTests {
    @Test
    func headerCarriesTheJPEGLengthAndTheFrameNumber() throws {
        // Example header from the contract: 327680 bytes, frame number 5.
        let jpeg = Data(repeating: 0xD9, count: 327_680)

        let frame = try USBDisplayStreamFrame.encode(jpeg: jpeg, frameNumber: 5)

        #expect(frame.prefix(USBDisplayStreamFrame.headerByteCount) == hex("0000030000000000e001200305000014"))
        #expect(frame.dropFirst(USBDisplayStreamFrame.headerByteCount) == jpeg)

        // crc16 zero, type 3, cmd 0, x and y zero, 480×800; the whole frame is the 16-byte header plus the JPEG body.
        let smallJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let small = try USBDisplayStreamFrame.encode(jpeg: smallJPEG, frameNumber: 1)
        #expect(small == hex("0000030000000000e001200301100000") + smallJPEG)
    }

    @Test
    func frameNumberKeepsItsLowTenBits() throws {
        let frame = try USBDisplayStreamFrame.encode(jpeg: Data([1]), frameNumber: 0b100_0000_0101)

        // Length 1 occupies the high 22 bits, and the frame number keeps only the low 10 bits.
        #expect(frame.dropFirst(12).prefix(4) == hex("05040000"))
    }

    @Test
    func imagesOutsideTheLengthRangeAreRejected() {
        #expect(throws: USBDisplayStreamFrame.EncodeError.emptyJPEG) {
            try USBDisplayStreamFrame.encode(jpeg: Data(), frameNumber: 1)
        }
        #expect(throws: USBDisplayStreamFrame.EncodeError.jpegTooLarge(327_681)) {
            try USBDisplayStreamFrame.encode(jpeg: Data(repeating: 0, count: 327_681), frameNumber: 1)
        }
    }

    /// The single-frame limit the host allows equals the limit the device can receive: frames over the device limit are rejected at the host entry and do not occupy the device link.
    @Test
    func hostAdmitsExactlyWhatTheDeviceAccepts() {
        #expect(DevicePluginDisplayParameters.current.maxFrameBytes == USBDisplayStreamFrame.maxJPEGByteCount)
    }

    private func hex(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map {
            UInt8(text.dropFirst($0).prefix(2), radix: 16)!
        })
    }
}
