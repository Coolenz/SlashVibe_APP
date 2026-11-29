import Foundation

/// Arbitrary JSON passed through between a plugin and its in-App page (the host does not interpret the content).
public indirect enum PluginLinkJSON: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([PluginLinkJSON])
    case object([String: PluginLinkJSON])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([PluginLinkJSON].self) { self = .array(value) }
        else if let value = try? container.decode([String: PluginLinkJSON].self) { self = .object(value) }
        else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a JSON value")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// Plugin → host: sent to the plugin's own in-App page (manifest `page`).
public struct PluginLinkPagePost: Equatable, Sendable, Codable {
    public let data: PluginLinkJSON

    public init(data: PluginLinkJSON) { self.data = data }
}

/// Host → plugin: a message sent by the plugin page.
public struct PluginLinkPageMessage: Equatable, Sendable, Codable {
    public let data: PluginLinkJSON

    public init(data: PluginLinkJSON) { self.data = data }
}

/// Plugin → host: sidebar badge; a missing or null `text` clears the badge.
public struct PluginLinkBadge: Equatable, Sendable, Codable {
    public static let maximumLength = 8

    public let text: String?

    public init(text: String?) { self.text = text }
}

/// Plugin → host: component-tree device UI (an either/or with pixel frames), valid only within an active display session;
/// the host natively draws it into an image, pre-rotates it by the frame size of `displayStarted`, and sends it through the pixel frame channel.
/// For the component catalog see plugin-link-v1 "Component-tree device UI".
public struct PluginLinkDisplayView: Equatable, Sendable, Codable {
    public let tree: PluginLinkJSON

    public init(tree: PluginLinkJSON) { self.tree = tree }
}

/// Host → plugin: the App interface language changed (`en` / `zh-Hans`).
public struct PluginLinkLanguageChanged: Equatable, Sendable, Codable {
    public let language: String

    public init(language: String) { self.language = language }
}
