import Foundation
import Testing

/// Business body of one sample picked by name from the upstream shared vectors `usb-pw-hdlc-v1-vectors.json`.
enum USBSharedVectors {
    struct Vector: Decodable {
        let name: String
        let payloadHex: String

        private enum CodingKeys: String, CodingKey {
            case name
            case payloadHex = "payload_hex"
        }
    }

    static func payload(named name: String) throws -> Data {
        try payload(named: name, file: "usb-pw-hdlc-v1-vectors.json")
    }

    /// The address 1 sample table .
    static func screenV6Payload(named name: String) throws -> Data {
        try payload(named: name, file: "usb-pw-hdlc-v1-screen-v6-vectors.json")
    }

    private static func payload(named name: String, file: String) throws -> Data {
        let data = try Data(contentsOf: DeviceProtocolFixturePaths.url(named: file))
        let vectors = try JSONDecoder().decode([Vector].self, from: data)
        let hex = try #require(vectors.first { $0.name == name }?.payloadHex)
        let digits = Array(hex)
        return Data(stride(from: 0, to: digits.count, by: 2).compactMap {
            UInt8(String(digits[$0]) + String(digits[$0 + 1]), radix: 16)
        })
    }
}
