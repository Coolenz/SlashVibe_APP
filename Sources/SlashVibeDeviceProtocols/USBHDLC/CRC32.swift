import Foundation

public enum CRC32 {
    private static let table: [UInt32] = {
        (0..<256).map { byte in
            var value = UInt32(byte)
            for _ in 0..<8 {
                if value & 1 == 1 {
                    value = 0xEDB88320 ^ (value >> 1)
                } else {
                    value >>= 1
                }
            }
            return value
        }
    }()

    public static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = Self.table[index] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}
