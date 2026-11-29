import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// PluginLink JSON payload ↔ Domain shapes: page messages pass through (`PluginValue`) and the component-tree device UI
/// (`DevicePluginView`, the component catalog of plugin-link-v1 "Component-tree device UI").
enum DevicePluginViewParser {
    struct TreeError: Error, Equatable { let message: String }

    /// Component tree limits (plugin-link-v1 "Component-tree device UI"): a tree is laid out into one frame on the main thread,
    /// and when exceeded the whole tree is rejected, a frame-rejected notification is sent and the connection stays.
    enum Limits {
        static let nodes = 200
        static let listItems = 50
        static let textLength = 500
        static let spacing: ClosedRange<Double> = 0...200
    }

    static func value(from json: PluginLinkJSON) -> PluginValue {
        switch json {
        case .null: .null
        case .bool(let flag): .bool(flag)
        case .number(let number): .number(number)
        case .string(let string): .string(string)
        case .array(let array): .array(array.map(value(from:)))
        case .object(let object): .object(object.mapValues(value(from:)))
        }
    }

    static func json(from value: PluginValue) -> PluginLinkJSON {
        switch value {
        case .null: .null
        case .bool(let flag): .bool(flag)
        case .number(let number): .number(number)
        case .string(let string): .string(string)
        case .array(let array): .array(array.map(json(from:)))
        case .object(let object): .object(object.mapValues(json(from:)))
        }
    }

    /// An unknown component, an out-of-bounds image path or exceeding `Limits` rejects the whole tree, avoiding half-drawn output.
    static func view(from json: PluginLinkJSON) throws(TreeError) -> DevicePluginView {
        var budget = Limits.nodes
        return try view(from: json, budget: &budget)
    }

    private static func view(from json: PluginLinkJSON, budget: inout Int) throws(TreeError) -> DevicePluginView {
        budget -= 1
        guard budget >= 0 else { throw TreeError(message: "tree has more than \(Limits.nodes) nodes") }
        guard case .object(let node) = json, case .string(let type)? = node["type"] else {
            throw TreeError(message: "node needs a type")
        }
        func string(_ key: String, in object: [String: PluginLinkJSON]) throws(TreeError) -> String? {
            guard case .string(let text)? = object[key] else { return nil }
            guard text.count <= Limits.textLength else {
                throw TreeError(message: "\(key) is longer than \(Limits.textLength) characters")
            }
            return text
        }
        func number(_ key: String, in object: [String: PluginLinkJSON]) -> Double? {
            if case .number(let value)? = object[key] { return value }
            return nil
        }
        func tone(_ object: [String: PluginLinkJSON]) throws(TreeError) -> DevicePluginView.Tone {
            DevicePluginView.Tone(rawValue: try string("tone", in: object) ?? "") ?? .normal
        }
        func objects(_ key: String) throws(TreeError) -> [[String: PluginLinkJSON]] {
            guard case .array(let items)? = node[key] else { return [] }
            guard items.count <= Limits.listItems else {
                throw TreeError(message: "\(key) has more than \(Limits.listItems) entries")
            }
            return items.compactMap { if case .object(let item) = $0 { item } else { nil } }
        }
        func date(_ key: String) throws(TreeError) -> Date? {
            guard let text = try string(key, in: node) else { return nil }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
        }
        switch type {
        case "stack":
            var children: [DevicePluginView] = []
            if case .array(let items)? = node["children"] {
                for item in items { children.append(try view(from: item, budget: &budget)) }
            }
            let axis = DevicePluginView.Axis(rawValue: try string("axis", in: node) ?? "vertical") ?? .vertical
            let spacing = min(max(number("spacing", in: node) ?? 12, Limits.spacing.lowerBound), Limits.spacing.upperBound)
            return .stack(axis: axis, spacing: spacing, children: children)
        case "text":
            let style = DevicePluginView.TextStyle(rawValue: try string("style", in: node) ?? "body") ?? .body
            return .text(try string("text", in: node) ?? "", style: style, tone: try tone(node))
        case "list":
            var items: [DevicePluginView.ListItem] = []
            for item in try objects("items") {
                items.append(DevicePluginView.ListItem(
                    title: try string("title", in: item) ?? "", caption: try string("caption", in: item),
                    tone: try tone(item)))
            }
            // A non-integer or out-of-Int-range index is treated as unselected (calling Int(_:) directly would crash the host).
            return .list(items: items, selected: number("selected", in: node).flatMap { Int(exactly: $0) })
        case "stat":
            let value: String = switch node["value"] {
            case .string?: try string("value", in: node) ?? ""
            case .number(let number)?: Int(exactly: number).map(String.init) ?? String(number)
            default: ""
            }
            return .stat(value: value, label: try string("label", in: node) ?? "")
        case "progress":
            return .progress(fraction: min(max(number("value", in: node) ?? 0, 0), 1),
                             ring: try string("style", in: node) == "ring")
        case "timer":
            return .timer(until: try date("until"), since: try date("since"),
                          large: try string("style", in: node) == "large")
        case "icon":
            return .icon(name: try string("name", in: node) ?? "")
        case "image":
            guard let path = try string("path", in: node), !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"),
                  !path.split(separator: "/").contains("..") else {
                throw TreeError(message: "image path must stay inside the plugin directory")
            }
            return .image(path: path)
        case "hints":
            var hints: [DevicePluginView.KeyHint] = []
            for item in try objects("items") {
                hints.append(DevicePluginView.KeyHint(
                    key: try string("key", in: item) ?? "", label: try string("label", in: item) ?? ""))
            }
            return .hints(hints)
        default:
            throw TreeError(message: "unknown component \(type)")
        }
    }
}
