import Foundation

/// Three-part firmware version of P4 (Screen) (major.minor.patch, e.g. 0.3.55).
/// No packed representation; segment width is UInt16 with no 255 cap (unlike TX/RX, which are UInt8 constrained by packing).
/// Not comparable or assignable with the TX/RX version types — cross-target version comparison does not exist at the type-system level.
/// Codable uses a single-value string (a bare string on the wire); a bad version is rejected at the decoding layer.
public struct P4FirmwareVersion: Sendable, Equatable, Comparable, Codable, CustomStringConvertible {
    public let major: UInt16
    public let minor: UInt16
    public let patch: UInt16

    public init(major: UInt16, minor: UInt16, patch: UInt16) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers = [UInt16]()
        numbers.reserveCapacity(3)
        for part in parts {
            guard let number = UInt16(part) else { return nil }
            numbers.append(number)
        }
        self.init(major: numbers[0], minor: numbers[1], patch: numbers[2])
    }

    public var text: String { "\(major).\(minor).\(patch)" }
    public var description: String { text }

    public static func < (lhs: P4FirmwareVersion, rhs: P4FirmwareVersion) -> Bool {
        for (a, b) in zip([lhs.major, lhs.minor, lhs.patch], [rhs.major, rhs.minor, rhs.patch]) where a != b {
            return a < b
        }
        return false
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Self(string: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "malformed P4 version '\(raw)'")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}
