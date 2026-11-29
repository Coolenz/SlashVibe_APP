import Foundation
import SlashVibeDeviceProtocols

/// Recursive JSON value, used to carry the `tool_input` /
/// `tool_response` in the hook payload whose shape varies with `tool_name`. The adapter reads only structured fields and does not leak raw JSON into the Domain.
///
/// This type is provider-agnostic and shared by all CLI adapters.
public enum HookJSON: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([HookJSON])
    case object([String: HookJSON])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([HookJSON].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: HookJSON].self) {
            self = .object(object)
        } else {
            self = .null
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let bool):
            try container.encode(bool)
        case .number(let number):
            try container.encode(number)
        case .string(let string):
            try container.encode(string)
        case .array(let array):
            try container.encode(array)
        case .object(let object):
            try container.encode(object)
        }
    }

    public var string: String? {
        if case .string(let string) = self { return string }
        return nil
    }

    public var bool: Bool? {
        if case .bool(let bool) = self { return bool }
        return nil
    }

    public var number: Double? {
        if case .number(let number) = self { return number }
        return nil
    }

    public var object: [String: HookJSON]? {
        if case .object(let object) = self { return object }
        return nil
    }

    public var array: [HookJSON]? {
        if case .array(let array) = self { return array }
        return nil
    }

    public func value(forKey key: String) -> HookJSON? {
        object?[key]
    }

    /// If self is a `.string` whose content is valid JSON, parse and return it; otherwise return self.
    /// Codex `tool_response` often arrives as a JSON-encoded string and needs a second parse.
    public var parsed: HookJSON {
        guard case .string(let raw) = self,
              let data = raw.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(HookJSON.self, from: data) else {
            return self
        }
        return parsed
    }
}
