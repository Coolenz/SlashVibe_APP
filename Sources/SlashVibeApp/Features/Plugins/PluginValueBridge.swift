import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SwiftUI

/// Conversion between web page messages (`[String: Any]`) and `PluginValue`.
enum PluginValueBridge {
    static func value(from object: Any?) -> PluginValue {
        switch object {
        case nil, is NSNull: return .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            return .number(number.doubleValue)
        case let string as String: return .string(string)
        case let array as [Any]: return .array(array.map { value(from: $0) })
        case let dictionary as [String: Any]: return .object(dictionary.mapValues { value(from: $0) })
        default: return .null
        }
    }

    static func object(from value: PluginValue) -> Any {
        switch value {
        case .null: NSNull()
        case .bool(let flag): flag
        case .number(let number): number
        case .string(let string): string
        case .array(let array): array.map { object(from: $0) }
        case .object(let dictionary): dictionary.mapValues { object(from: $0) }
        }
    }
}
