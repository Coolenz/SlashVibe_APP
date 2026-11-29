import Foundation

/// TX battery methods on address 2: `TX/status.battery.read` reads the current sample, and `TX/status.battery.changed`
/// is an active event the device emits when the sample facts change.
/// Firmware: `sv_ctl1_tx_battery` and `sv_ctl1_poll_tx_power` in `components/sv_hostlink/src/control/runtime/ctl1_mic.c`.
public enum USBTXBatteryControl {
    public static let read = USBControlMethod(target: .controller, name: "status.battery.read")
    public static let changedEvent = USBControlMethod(target: .controller, name: "status.battery.changed")
}

public enum USBTXBatteryError: Error, Equatable, Sendable {
    /// The reply or event is a valid control message, but not what a battery method should return.
    case malformed
}

/// One sample of TX battery. The `ok` members of a read and the `event` members of a change event share the same layout.
public struct USBTXBattery: Codable, Equatable, Sendable {
    public enum Freshness: String, Codable, Sendable, Equatable {
        case fresh
        case stale
        case noSample = "no_sample"
    }

    /// The time window after which the device judges a sample stale. When the sample age is outside the window, or the device marks the sample invalid,
    /// `freshness` is `stale`.
    /// Firmware: `BATTERY_STALE_MS` in `components/sv_mic/src/device/mic_status.c`.
    public static let freshWindowMilliseconds: UInt32 = 15_000

    public let freshness: Freshness
    public let isValid: Bool
    /// Has a value only when the measurement is valid.
    public let percent: UInt8?
    public let isCharging: Bool
    public let hasExternalPower: Bool
    /// Milliseconds elapsed since the sample when the device generated this body. nil when there is no sample, and the charging and external power flags are false.
    public let ageMilliseconds: UInt32?

    public init(
        freshness: Freshness,
        isValid: Bool,
        percent: UInt8?,
        isCharging: Bool,
        hasExternalPower: Bool,
        ageMilliseconds: UInt32?
    ) {
        self.freshness = freshness
        self.isValid = isValid
        self.percent = percent
        self.isCharging = isCharging
        self.hasExternalPower = hasExternalPower
        self.ageMilliseconds = ageMilliseconds
    }

    public init(fields: [String: PluginLinkJSON]) throws {
        self = try Self.decode(fields)
    }

    private static func decode(_ fields: [String: PluginLinkJSON]) throws -> USBTXBattery {
        guard case .string(let freshnessName)? = fields["freshness"],
              let freshness = Freshness(rawValue: freshnessName),
              case .bool(let isValid)? = fields["valid"] else {
            throw USBTXBatteryError.malformed
        }
        let percent: UInt8?
        if case .number(let value)? = fields["percent"] {
            // A percentage is carried only when valid; an out-of-range value is not a percentage.
            guard isValid, let exact = UInt8(exactly: value), exact <= 100 else {
                throw USBTXBatteryError.malformed
            }
            percent = exact
        } else {
            guard !isValid else { throw USBTXBatteryError.malformed }
            percent = nil
        }
        guard freshness != .noSample else {
            guard !isValid else { throw USBTXBatteryError.malformed }
            return USBTXBattery(
                freshness: .noSample, isValid: false, percent: nil,
                isCharging: false, hasExternalPower: false, ageMilliseconds: nil)
        }
        guard case .bool(let isCharging)? = fields["charging"],
              case .bool(let hasExternalPower)? = fields["external_power"],
              case .number(let age)? = fields["age_ms"],
              let ageMilliseconds = UInt32(exactly: age) else {
            throw USBTXBatteryError.malformed
        }
        return USBTXBattery(
            freshness: freshness, isValid: isValid, percent: percent,
            isCharging: isCharging, hasExternalPower: hasExternalPower,
            ageMilliseconds: ageMilliseconds)
    }

    private enum CodingKeys: String, CodingKey {
        case freshness
        case isValid = "valid"
        case percent
        case isCharging = "charging"
        case hasExternalPower = "external_power"
        case ageMilliseconds = "age_ms"
    }
}
