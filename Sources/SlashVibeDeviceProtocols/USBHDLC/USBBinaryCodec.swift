import Foundation

public enum USBBinaryCodec {
    public static func uint8(_ value: UInt8) -> Data {
        Data([value])
    }

    public static func int8(_ value: Int8) -> Data {
        Data([UInt8(bitPattern: value)])
    }

    public static func uint16(_ value: UInt16) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    public static func int16(_ value: Int16) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    public static func uint32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    public static func int32(_ value: Int32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    public static func uint64(_ value: UInt64) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    public static func int64(_ value: Int64) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    public static func readUInt16(_ data: Data, offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    public static func readInt16(_ data: Data, offset: Int) -> Int16? {
        readUInt16(data, offset: offset).map { Int16(bitPattern: $0) }
    }

    public static func readUInt32(_ data: Data, offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    public static func readUInt64(_ data: Data, offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        var value: UInt64 = 0
        for index in 0..<8 {
            value |= UInt64(data[offset + index]) << UInt64(index * 8)
        }
        return value
    }

    public static func fixedUTF8(_ value: String, byteCount: Int) -> Data {
        let truncated = UTF8SafeTruncator.truncated(value, maxByteCount: byteCount)
        var data = Data(truncated.utf8)
        if data.count < byteCount {
            data.append(Data(repeating: 0, count: byteCount - data.count))
        }
        return data
    }

    public static func variableUTF8(_ value: String, maxByteCount: Int) -> Data {
        Data(UTF8SafeTruncator.truncated(value, maxByteCount: maxByteCount).utf8)
    }
}
