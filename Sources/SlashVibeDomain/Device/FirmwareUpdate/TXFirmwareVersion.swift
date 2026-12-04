import Foundation

/// Four-part firmware version of TX (transmitter = controller: keys, joystick, microphone; Pogo/USB plugs into the dock to connect to P4),
/// e.g. 1.1.0.108. Same origin as the firmware manifest's revision_string; the packed form
/// major<<24|minor<<16|patch<<8|build corresponds to the device protocol's revision: UInt32
/// (source-of-truth example: AC710TX 16842860 ↔ "1.1.0.108").
/// Isomorphic implementation to RXFirmwareVersion with independent identity: cross-target version comparison does not exist at the type-system level.
/// Codable uses a single-value string (a bare string on the wire); a bad version is rejected at the decoding layer.
public struct TXFirmwareVersion: Sendable, Equatable, Comparable, Codable, CustomStringConvertible {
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

    /// Device-protocol packed form (the revision reported by TX OTA QUERY is this value).
    public var packed: UInt32 {
        UInt32(major) << 24 | UInt32(minor) << 16 | UInt32(patch) << 8 | UInt32(build)
    }

    /// Same shape as revision_string (e.g. "1.1.0.108").
    public var text: String { "\(major).\(minor).\(patch).\(build)" }
    public var description: String { text }

    /// Compare by packed value; equivalent to segment-by-segment numeric comparison (big-endian packing preserves order).
    public static func < (lhs: TXFirmwareVersion, rhs: TXFirmwareVersion) -> Bool {
        lhs.packed < rhs.packed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Self(string: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "malformed TX version '\(raw)'")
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
