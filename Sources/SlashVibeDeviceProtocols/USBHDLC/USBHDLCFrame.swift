import Foundation

/// Logical addresses of `pw_hdlc` on the Screen USB CDC link. All addresses share one serial connection, one read loop and one serial writer.
public enum USBHDLCAddress: UInt8, Sendable, Equatable, CaseIterable {
    /// Device business: session identity, snapshots and commit results, input, interaction, sound effects.
    case deviceBusiness = 1
    /// Control messages: one JSON object per frame.
    case controlMessage = 2
    /// Real-time audio. The device's frame layer accepts this address; Screen V6 recording and playback go over UAC2, and host app business does not use it.
    case audio = 3
    /// Debug: one command per frame, or one line of a command result.
    case debug = 4
    /// Maintenance: firmware upgrade, screenshots and bridge upgrade.
    case maintenance = 5

    /// The address byte on the wire. Pigweed encodes a single-byte address as `address << 1 | 1`.
    var wireByte: UInt8 { (rawValue << 1) | 1 }

    init?(wireByte: UInt8) {
        guard wireByte & 1 == 1, let address = Self(rawValue: wireByte >> 1) else { return nil }
        self = address
    }
}

/// The business body of one `pw_hdlc` unnumbered information frame, with the outer address, control byte and checksum already removed.
public struct USBHDLCFrame: Equatable, Sendable {
    public let address: USBHDLCAddress
    public let body: Data

    public init(address: USBHDLCAddress, body: Data) {
        precondition(
            body.count <= USBHDLCFrameCodec.maximumBodyLength,
            "pw_hdlc body \(body.count) exceeds cap \(USBHDLCFrameCodec.maximumBodyLength)"
        )
        self.address = address
        self.body = body
    }
}

public enum USBHDLCFrameCodec {
    public static let flag: UInt8 = 0x7E
    public static let escape: UInt8 = 0x7D
    public static let escapeXor: UInt8 = 0x20
    /// Control byte of an unnumbered information frame, used by every frame sent from both ends.
    public static let unnumberedInformationControl: UInt8 = 0x03
    static let fcsLength = 4
    /// Combined byte count of the address byte and control byte, at the very front of each frame's content.
    static let headerLength = 2
    /// Upper limit of one frame's business body, including that business's own metadata.
    public static let maximumBodyLength = 2304
    /// Maximum bytes of one frame on the wire: the two flags at the start and end, plus the worst case where the address, control byte, body and FCS are all escaped byte by byte.
    public static let maximumEncodedLength = 2 + 2 * (headerLength + maximumBodyLength + fcsLength)
    /// Length range of one frame's content after unescaping: the shortest has only the address, control byte and FCS, and the longest adds a full body.
    static let contentLengthRange = (headerLength + fcsLength)...(headerLength + maximumBodyLength + fcsLength)

    /// Frame content is, in order, the address byte, control byte, body and FCS. FCS is a standard CRC-32 covering all bytes before it, stored little-endian.
    public static func encode(_ frame: USBHDLCFrame) -> Data {
        var content = Data(capacity: headerLength + frame.body.count + fcsLength)
        content.append(frame.address.wireByte)
        content.append(unnumberedInformationControl)
        content.append(frame.body)
        USBHDLCLittleEndian.append(CRC32.checksum(content), to: &content)

        var encoded = Data(capacity: maximumEncodedLength)
        encoded.append(flag)
        for byte in content {
            if byte == flag || byte == escape {
                encoded.append(escape)
                encoded.append(byte ^ escapeXor)
            } else {
                encoded.append(byte)
            }
        }
        encoded.append(flag)
        return encoded
    }

    /// Decodes the content of one frame, i.e. the bytes after removing the start/end flags and escapes. Returns nil when the checksum fails or the format is invalid.
    static func decodeContent(_ content: Data) -> USBHDLCFrame? {
        let start = content.startIndex
        guard contentLengthRange.contains(content.count),
              content[content.index(start, offsetBy: 1)] == unnumberedInformationControl,
              let address = USBHDLCAddress(wireByte: content[start]) else { return nil }
        let bodyStart = content.index(start, offsetBy: headerLength)
        let fcsStart = content.index(content.endIndex, offsetBy: -fcsLength)
        guard CRC32.checksum(Data(content[start..<fcsStart]))
                == USBHDLCLittleEndian.readUInt32(content, at: fcsStart) else { return nil }
        return USBHDLCFrame(address: address, body: Data(content[bodyStart..<fcsStart]))
    }
}

/// Multi-byte integers in a pw_hdlc business body are always little-endian.
enum USBHDLCLittleEndian {
    static func append(_ value: UInt32, to data: inout Data) {
        Swift.withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    static func append(_ value: UInt64, to data: inout Data) {
        Swift.withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    /// Reads 4 bytes starting at `index`. All 4 bytes must be within the range of `data`.
    static func readUInt32(_ data: Data, at index: Data.Index) -> UInt32 {
        UInt32(read(data, at: index, byteCount: 4))
    }

    /// Reads 8 bytes starting at `index`. All 8 bytes must be within the range of `data`.
    static func readUInt64(_ data: Data, at index: Data.Index) -> UInt64 {
        read(data, at: index, byteCount: 8)
    }

    private static func read(_ data: Data, at index: Data.Index, byteCount: Int) -> UInt64 {
        precondition(
            index >= data.startIndex && index + byteCount <= data.endIndex,
            "little-endian read of \(byteCount) bytes at \(index) is out of bounds"
        )
        var value: UInt64 = 0
        for offset in (0..<byteCount).reversed() {
            value = (value << 8) | UInt64(data[data.index(index, offsetBy: offset)])
        }
        return value
    }
}
