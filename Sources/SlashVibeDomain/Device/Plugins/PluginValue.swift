import Foundation

/// Arbitrary JSON value passed through between a plugin and its in-App page.
public indirect enum PluginValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([PluginValue])
    case object([String: PluginValue])

    public subscript(key: String) -> PluginValue? {
        if case .object(let dictionary) = self { return dictionary[key] }
        return nil
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}

/// Component-tree device UI (plugin-link-v1 "Component-tree device UI"): the App draws it on an 800×480 logical canvas, pre-rotates it, and sends it through the pixel frame channel.
public indirect enum DevicePluginView: Hashable, Sendable {
    public enum Axis: String, Hashable, Sendable { case horizontal, vertical }
    public enum TextStyle: String, Hashable, Sendable { case title, body, caption }
    public enum Tone: String, Hashable, Sendable { case normal, accent, warning, error }

    public struct ListItem: Hashable, Sendable {
        public let title: String
        public let caption: String?
        public let tone: Tone

        public init(title: String, caption: String?, tone: Tone) {
            self.title = title
            self.caption = caption
            self.tone = tone
        }
    }

    public struct KeyHint: Hashable, Sendable {
        public let key: String
        public let label: String

        public init(key: String, label: String) {
            self.key = key
            self.label = label
        }
    }

    case stack(axis: Axis, spacing: Double, children: [DevicePluginView])
    case text(String, style: TextStyle, tone: Tone)
    /// Joystick up/down is handled and redrawn by the plugin-side client library (`device.onSelect`).
    case list(items: [ListItem], selected: Int?)
    case stat(value: String, label: String)
    case progress(fraction: Double, ring: Bool)
    /// The host draws once only when it receives a component tree; for a ticking seconds display the plugin resends every second.
    case timer(until: Date?, since: Date?, large: Bool)
    /// Built-in icon name (lucide).
    case icon(name: String)
    /// Relative path inside the package.
    case image(path: String)
    case hints([KeyHint])
    /// Full-screen JPEG (logical landscape).
    case frame(Data)
}
