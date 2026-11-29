import Foundation

/// Plugin config value: JSON-native scalar in the hosted store and the injected file. secret and choice are persisted
/// as string -- secrecy of the value is carried by storage permissions and log discipline, the wire form does not distinguish (ADR 0007
/// decision 4: config and secrets share one zone and one injection path).
public enum DevicePluginConfigValue: Sendable, Equatable, Codable {
    case string(String)
    case number(Double)
    case boolean(Bool)

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        // Type check order: Bool before Double, otherwise JSON true would be bridged by NSNumber
        // and swallowed into 1.0.
        if let value = try? container.decode(Bool.self) {
            self = .boolean(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .boolean(let value): try container.encode(value)
        }
    }
}
