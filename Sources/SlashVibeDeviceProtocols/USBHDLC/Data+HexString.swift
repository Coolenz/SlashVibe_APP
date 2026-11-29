import Foundation

extension Data {
    /// Two uppercase hexadecimal digits per byte, with no separator.
    var hexString: String {
        map { String(format: "%02X", $0) }.joined()
    }
}
