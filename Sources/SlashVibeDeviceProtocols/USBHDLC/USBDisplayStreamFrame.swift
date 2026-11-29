import Foundation

/// One full-screen image on the Vendor interface Bulk OUT: a 16-byte header plus a whole 480×800 Baseline JPEG.
/// The device receives the image by the byte count in the header, not by transfer boundaries, so the header and JPEG of one image must be sent contiguously in a single write,
/// and it only accepts images when the device is already in `streaming` mode.
/// Firmware: `sv_udisp_jpeg_size` in `components/sv_streaming/udisp.c`.
public enum USBDisplayStreamFrame {
    public static let headerByteCount = 16
    /// Only 22 bits of the byte count in the header are usable.
    public static let maxJPEGByteCount = 320 * 1024
    public static let width: UInt16 = 480
    public static let height: UInt16 = 800

    public enum EncodeError: Error, Equatable, Sendable {
        case emptyJPEG
        case jpegTooLarge(Int)
    }

    /// `frameNumber` keeps only the low 10 bits; incrementing within a session is the caller's responsibility.
    public static func encode(jpeg: Data, frameNumber: UInt32) throws -> Data {
        guard !jpeg.isEmpty else { throw EncodeError.emptyJPEG }
        guard jpeg.count <= maxJPEGByteCount else { throw EncodeError.jpegTooLarge(jpeg.count) }

        var frame = Data(capacity: headerByteCount + jpeg.count)
        frame.append(USBBinaryCodec.uint16(0))  // crc16: the device does not read it, keep it zero
        frame.append(contentsOf: [3, 0])  // type 3 means JPEG; cmd is 0
        frame.append(USBBinaryCodec.uint16(0))  // x
        frame.append(USBBinaryCodec.uint16(0))  // y
        frame.append(USBBinaryCodec.uint16(width))
        frame.append(USBBinaryCodec.uint16(height))
        frame.append(USBBinaryCodec.uint32(UInt32(jpeg.count) << 10 | (frameNumber & 0x3FF)))
        frame.append(jpeg)
        return frame
    }
}
