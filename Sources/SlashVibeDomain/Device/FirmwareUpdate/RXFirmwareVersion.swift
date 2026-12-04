import Foundation

/// Four-part firmware version of RX (receiver = 2.4GHz receiver module, bridged through the P4 UART inside the dock), e.g. 1.0.0.37.
/// Semantics are the same as TXFirmwareVersion (source-of-truth example: AC710RX 16777253 ↔ "1.0.0.37"),
/// and the type is separate to forbid cross-target comparison.
/// Codable uses a single-value string (a bare string on the wire); a bad version is rejected at the decoding layer.
public struct RXFirmwareVersion: Sendable, Equatable, Comparable, Codable, CustomStringConvertible {
    public let major: UInt8
    public let minor: UInt8
    public let patch: UInt8
    public let build: UInt8

    public init(major: UInt8, minor: UInt8, patch: UInt8, build: UInt8) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.build = build
    }

    public init?(string: String) {
        guard let numbers = Self.fourPartNumbers(string) else { return nil }
        self.init(major: numbers[0], minor: numbers[1], patch: numbers[2], build: numbers[3])
    }

    public init?(packed: UInt32) {
        self.init(major: UInt8((packed >> 24) & 0xFF),
                  minor: UInt8((packed >> 16) & 0xFF),
                  patch: UInt8((packed >> 8) & 0xFF),
                  build: UInt8(packed & 0xFF))
    }

    /// Device-protocol packed form (the revision reported by RX OTA QUERY is this value).
    public var packed: UInt32 {
        UInt32(major) << 24 | UInt32(minor) << 16 | UInt32(patch) << 8 | UInt32(build)
    }

    public var text: String { "\(major).\(minor).\(patch).\(build)" }
    public var description: String { text }

    public static func < (lhs: RXFirmwareVersion, rhs: RXFirmwareVersion) -> Bool {
        lhs.packed < rhs.packed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Self(string: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "malformed RX version '\(raw)'")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    private static func fourPartNumbers(_ string: String) -> [UInt8]? {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var numbers = [UInt8]()
        numbers.reserveCapacity(4)
        for part in parts {
            guard let number = UInt8(part) else { return nil }
            numbers.append(number)
        }
        return numbers
    }
}
