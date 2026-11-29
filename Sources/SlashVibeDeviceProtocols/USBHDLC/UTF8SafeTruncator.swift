import Foundation

enum UTF8SafeTruncator {
    static func truncated(_ string: String, maxByteCount: Int) -> String {
        guard maxByteCount > 0 else { return "" }
        let utf8 = Array(string.utf8)
        guard utf8.count > maxByteCount else { return string }

        var upperBound = maxByteCount
        while upperBound > 0 && (utf8[upperBound] & 0b1100_0000) == 0b1000_0000 {
            upperBound -= 1
        }
        return String(decoding: utf8.prefix(upperBound), as: UTF8.self)
    }
}
