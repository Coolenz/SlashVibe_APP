//
//  SlashVibe PluginLink client, Swift edition.
//
//  One file with no dependencies that speaks PluginLink v1 to the SlashVibe app.
//  Compile it together with your plugin:
//
//      swiftc -O PluginLinkClient.swift main.swift -o my-plugin
//
//  The library owns the handshake, the heartbeat, reconnects, retries and the
//  display keep-alive. A plugin is two functions: `activate` and `deactivate`.
//
//  The wire contract is specified in sdk/docs/protocol.md. The Node edition of
//  this library, sdk/node/src/index.ts, follows the same rules under the same
//  names; Tests/.../PluginSDKConformanceTests drives both with one driver.
//
//  Everything runs on the main thread: the app's messages, the timers, and the
//  plugin's `activate` and `deactivate`. `SlashVibe.run(_:)` is the event loop
//  and never returns.
//

import Darwin
import Foundation

// MARK: - Values

/// A JSON value, as used in config files, state and page messages.
public indirect enum SlashVibeJSON: Equatable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SlashVibeJSON])
    case object([String: SlashVibeJSON])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([SlashVibeJSON].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: SlashVibeJSON].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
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

    /// Any encodable value as JSON, for `page.post` and `state.set`.
    public init<T: Encodable>(encoding value: T) throws {
        self = try JSONDecoder().decode(SlashVibeJSON.self, from: JSONEncoder().encode(value))
    }

    /// This value decoded as `T`.
    public func decode<T: Decodable>(as type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(self))
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// Only for numbers that are whole and that fit in an `Int`.
    public var intValue: Int? {
        if case .number(let value) = self, value.rounded() == value, abs(value) < 9e15 { return Int(value) }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var arrayValue: [SlashVibeJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: SlashVibeJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

extension SlashVibeJSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByNilLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(nilLiteral: ()) { self = .null }
    public init(arrayLiteral elements: SlashVibeJSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, SlashVibeJSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { first, _ in first }))
    }
}

// MARK: - Logging

private func writeLine(_ line: String, to stream: UnsafeMutablePointer<FILE>) {
    fputs(line + "\n", stream)
    // The app reads stdout and stderr through pipes, which hold text back until it is flushed.
    fflush(stream)
}

private func report(_ what: String, _ error: Error) {
    writeLine("[slashvibe] \(what): \(error.localizedDescription)", to: stderr)
}

private struct FileProblem: LocalizedError {
    let reason: String
    let path: String

    var errorDescription: String? { "\(reason): \(path)" }
}

// MARK: - Model

public enum SlashVibeLanguage: String, Equatable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"
}

public enum SlashVibeLogLevel: String {
    case debug
    case info
    case warning
    case error
}

/// A key the plugin can be told about: KEY1 to KEY3 fire on release, the others on a change.
public enum SlashVibeKey: String, Equatable {
    case key1 = "KEY1"
    case key2 = "KEY2"
    case key3 = "KEY3"
    case up = "UP"
    case down = "DOWN"
    case left = "LEFT"
    case right = "RIGHT"
}

/// One press or one release of KEY1 to KEY3. Pairing the two is up to the plugin.
public struct SlashVibeKeyEvent: Equatable {
    public let key: Int
    public let pressed: Bool
    public let sequence: Int
    public let eventTimeMs: Int
    public let generation: Int
}

/// Exactly one of `direction` and `reset` is set. The joystick has no press
/// source on the current device, so there is no click event.
public struct SlashVibeJoystickEvent: Equatable {
    public enum Direction: String, Equatable {
        case center, left, right, up, down
    }

    public let direction: Direction?
    public let reset: Bool
    public let sequence: Int
    public let eventTimeMs: Int
    public let generation: Int
}

public struct SlashVibeMicFormat: Equatable {
    public let sampleRate: Int
    public let channels: Int
    public let encoding: String
}

/// Where a microphone subscription captures from. A plugin holds one subscription at a time.
public enum SlashVibeMicOrigin: String, Equatable {
    /// The device's own microphone.
    case deviceMic
    /// The Mac's current default input.
    case systemMic
}

/// The geometry of an active display session. Take frame sizes from here, never from constants.
public struct SlashVibeDisplayParameters: Equatable {
    public let width: Int
    public let height: Int
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let format: String
    public let maxFrameBytes: Int
    public let fps: Int
}

public struct SlashVibeConfigChange: Equatable {
    public let key: String
    /// nil when the key was removed from the config file.
    public let value: SlashVibeJSON?
}

/// Sent by the app as the last message before it closes the connection.
public struct SlashVibeHostError: Equatable {
    public static let unauthorized = "unauthorized"
    public static let unsupportedVersion = "unsupportedVersion"
    public static let invalidMessage = "invalidMessage"

    public let code: String
    public let message: String
}

/// One message from the app. `op` names it; `fields` holds everything else.
public struct SlashVibeHostMessage: Equatable {
    public let op: String
    public let fields: [String: SlashVibeJSON]

    init?(_ text: String) {
        guard let data = text.data(using: .utf8),
              let message = try? JSONDecoder().decode(SlashVibeJSON.self, from: data),
              case .object(let object) = message,
              case .string(let op)? = object["op"] else { return nil }
        self.op = op
        var fields = object
        fields["op"] = nil
        self.fields = fields
    }

    func string(_ key: String) -> String? { fields[key]?.stringValue }

    func int(_ key: String) -> Int? { fields[key]?.intValue }

    func flag(_ key: String) -> Bool { fields[key]?.boolValue == true }
}

// MARK: - Component tree

/// One component of a screen the app draws for the plugin. Build a tree and pass it to `SlashVibe.Device.render`.
public enum SlashVibeViewNode: Equatable, Codable {
    case stack(axis: Axis = .vertical, spacing: Double? = nil, children: [SlashVibeViewNode] = [])
    case text(String, style: TextStyle = .body, tone: Tone = .normal)
    /// `selected` is the index of the selected row.
    case list(items: [ListItem] = [], selected: Int? = nil)
    case stat(value: StatValue, label: String? = nil)
    /// `fraction` is clamped to 0…1.
    case progress(_ fraction: Double, style: ProgressStyle = .bar)
    /// A countdown to `until`, or a count-up from `since`.
    case timer(until: Date? = nil, since: Date? = nil, large: Bool = false)
    /// `name` is a built-in icon name.
    case icon(_ name: String)
    /// `path` is inside the plugin directory. A path that escapes it rejects the whole tree.
    case image(path: String)
    case hints(_ items: [KeyHint])

    public enum Axis: String, Equatable {
        case vertical, horizontal
    }

    public enum TextStyle: String, Equatable {
        case title, body, caption
    }

    public enum Tone: String, Equatable, Codable {
        case normal, accent, warning, error
    }

    public enum ProgressStyle: Equatable {
        case bar, ring
    }

    /// Integers are shown as such; other numbers are shown as decimals.
    public enum StatValue: Equatable {
        case int(Int)
        case string(String)
        case double(Double)
    }

    public struct ListItem: Equatable, Codable {
        public var title: String? = nil
        public var caption: String? = nil
        public var tone: Tone? = nil

        public init(title: String? = nil, caption: String? = nil, tone: Tone? = nil) {
            self.title = title
            self.caption = caption
            self.tone = tone
        }
    }

    public struct KeyHint: Equatable, Codable {
        public var key: String? = nil
        public var label: String? = nil

        public init(key: String? = nil, label: String? = nil) {
            self.key = key
            self.label = label
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, axis, spacing, children, text, style, tone, items, selected, value, label, name, path, until, since, key
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        func string(_ key: CodingKeys) -> String? { try? container.decodeIfPresent(String.self, forKey: key) }
        func number(_ key: CodingKeys) -> Double? { try? container.decodeIfPresent(Double.self, forKey: key) }
        switch type {
        case "stack":
            let children = (try? container.decodeIfPresent([SlashVibeViewNode].self, forKey: .children)) ?? []
            self = .stack(
                axis: string(.axis).flatMap(Axis.init(rawValue:)) ?? .vertical,
                spacing: number(.spacing),
                children: children)
        case "text":
            self = .text(
                string(.text) ?? "",
                style: string(.style).flatMap(TextStyle.init(rawValue:)) ?? .body,
                tone: string(.tone).flatMap(Tone.init(rawValue:)) ?? .normal)
        case "list":
            let items = (try? container.decodeIfPresent([ListItem].self, forKey: .items)) ?? []
            self = .list(items: items, selected: number(.selected).flatMap { $0.rounded() == $0 ? Int($0) : nil })
        case "stat":
            let value: StatValue
            if let number = number(.value) {
                value = number.rounded() == number && abs(number) < 9e15 ? .int(Int(number)) : .double(number)
            } else {
                value = .string(string(.value) ?? "")
            }
            self = .stat(value: value, label: string(.label))
        case "progress":
            self = .progress(number(.value) ?? 0, style: string(.style) == "ring" ? .ring : .bar)
        case "timer":
            self = .timer(until: string(.until).flatMap(Self.date), since: string(.since).flatMap(Self.date),
                          large: string(.style) == "large")
        case "icon":
            self = .icon(string(.name) ?? "")
        case "image":
            guard let path = string(.path) else {
                throw DecodingError.dataCorruptedError(forKey: .path, in: container, debugDescription: "image needs a path")
            }
            self = .image(path: path)
        case "hints":
            self = .hints((try? container.decodeIfPresent([KeyHint].self, forKey: .items)) ?? [])
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "unknown component \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .stack(let axis, let spacing, let children):
            try container.encode("stack", forKey: .type)
            if axis != .vertical { try container.encode(axis.rawValue, forKey: .axis) }
            try container.encodeIfPresent(spacing, forKey: .spacing)
            if !children.isEmpty { try container.encode(children, forKey: .children) }
        case .text(let text, let style, let tone):
            try container.encode("text", forKey: .type)
            if !text.isEmpty { try container.encode(text, forKey: .text) }
            if style != .body { try container.encode(style.rawValue, forKey: .style) }
            if tone != .normal { try container.encode(tone.rawValue, forKey: .tone) }
        case .list(let items, let selected):
            try container.encode("list", forKey: .type)
            if !items.isEmpty { try container.encode(items, forKey: .items) }
            try container.encodeIfPresent(selected, forKey: .selected)
        case .stat(let value, let label):
            try container.encode("stat", forKey: .type)
            switch value {
            case .int(let number): try container.encode(number, forKey: .value)
            case .double(let number): try container.encode(number, forKey: .value)
            case .string(let text): try container.encode(text, forKey: .value)
            }
            try container.encodeIfPresent(label, forKey: .label)
        case .progress(let fraction, let style):
            try container.encode("progress", forKey: .type)
            try container.encode(min(max(fraction, 0), 1), forKey: .value)
            if style == .ring { try container.encode("ring", forKey: .style) }
        case .timer(let until, let since, let large):
            try container.encode("timer", forKey: .type)
            try container.encodeIfPresent(until.map(Self.iso), forKey: .until)
            try container.encodeIfPresent(since.map(Self.iso), forKey: .since)
            if large { try container.encode("large", forKey: .style) }
        case .icon(let name):
            try container.encode("icon", forKey: .type)
            try container.encode(name, forKey: .name)
        case .image(let path):
            try container.encode("image", forKey: .type)
            try container.encode(path, forKey: .path)
        case .hints(let items):
            try container.encode("hints", forKey: .type)
            try container.encode(items, forKey: .items)
        }
    }

    private static let fractionalDates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainDates = ISO8601DateFormatter()

    private static func date(_ text: String) -> Date? {
        fractionalDates.date(from: text) ?? plainDates.date(from: text)
    }

    private static func iso(_ date: Date) -> String {
        fractionalDates.string(from: date)
    }
}

// MARK: - Extension

/// Key-value storage in the plugin's data directory. It survives restarts and upgrades.
public final class SlashVibeState {
    private var values: [String: SlashVibeJSON]
    private let file: String?

    init(values: [String: SlashVibeJSON], file: String?) {
        self.values = values
        self.file = file
    }

    public func get(_ key: String) -> SlashVibeJSON? { values[key] }

    /// The file is replaced atomically: a crash in the middle of the write leaves the previous one intact.
    public func set(_ key: String, _ value: SlashVibeJSON) {
        values[key] = value
        guard let file else { return }
        do {
            try JSONEncoder().encode(SlashVibeJSON.object(values)).write(to: URL(fileURLWithPath: file), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        } catch {
            report("could not write the state file", error)
        }
    }
}

/// Handed to `activate`.
public struct SlashVibeContext {
    /// Absolute path of the plugin's data directory, or nil when the app did not provide one.
    public let dataPath: String?
    public let state: SlashVibeState
}

/// What a plugin is: two functions. Everything else is the feature.
public protocol SlashVibeExtension: AnyObject {
    /// Runs once per process, on the main thread, after the handshake and before `ready` is sent. Return once initialized.
    func activate(_ context: SlashVibeContext)

    /// Runs when the app wants the process to exit. Terminate child processes and close files here; finish within 2 seconds.
    func deactivate()
}

// MARK: - API

public enum SlashVibe {
    /// Connect to the app. Call it once, at the end of `main.swift`, on the main thread. Never returns.
    public static func run(_ plugin: SlashVibeExtension) -> Never {
        PluginLinkClient.shared.run(plugin)
    }

    /// True once `ready` was sent on the current connection, which is when the app shows the plugin as running.
    public static var ready: Bool { PluginLinkClient.shared.readySent }

    /// Capabilities the app advertised in `helloAck`. Empty until the handshake completes.
    public static var capabilities: Set<String> { PluginLinkClient.shared.advertisedCapabilities }

    /// Runs after each handshake: once at startup and again after every reconnect.
    public static func onReady(_ handler: @escaping () -> Void) {
        PluginLinkClient.shared.readyHandlers.append(handler)
    }

    /// The app is closing the connection. After `invalidMessage` the library reconnects;
    /// after `unauthorized` or `unsupportedVersion` the process exits.
    public static func onHostError(_ handler: @escaping (SlashVibeHostError) -> Void) {
        PluginLinkClient.shared.hostErrorHandlers.append(handler)
    }

    /// Write a line to the plugin's Output tab in the app.
    public static func log(_ message: String, level: SlashVibeLogLevel = .info) {
        PluginLinkClient.shared.log(message, level: level)
    }

    /// The device screen, its keys, its joystick and its speaker.
    public enum Device {
        /// Ask for the screen to send your own JPEG frames. Call it again after `stop()`. The library keeps
        /// asking while the screen is busy or no device is connected.
        public static func start(fps: Int? = nil) { PluginLinkClient.shared.startDisplay(fps: fps) }

        /// Describe the screen with a component tree. The app draws it and keeps it alive while the session lasts.
        public static func render(_ tree: SlashVibeViewNode) { PluginLinkClient.shared.render(tree) }

        /// Send one complete baseline JPEG of `width × height` as announced when the session started.
        public static func sendFrame(jpeg: Data) { PluginLinkClient.shared.sendFrame(jpeg: jpeg) }

        /// Send speaker audio: 32 kHz, mono, 16-bit signed little-endian PCM. Send 20 ms every 20 ms.
        public static func sendSpeaker(pcm: Data) { PluginLinkClient.shared.sendSpeaker(pcm: pcm) }

        /// Release the screen. `onHidden` fires at once; `onStopped` with `pluginRequested` once the app confirms.
        public static func stop() { PluginLinkClient.shared.stopDisplay() }

        /// Parameters of the active display session, or nil when there is none.
        public static var parameters: SlashVibeDisplayParameters? { PluginLinkClient.shared.displayParameters }

        /// KEY1 to KEY3 fire on release; joystick directions fire on a change.
        public static func onKey(_ handler: @escaping (SlashVibeKey) -> Void) {
            PluginLinkClient.shared.keyHandlers.append(handler)
        }

        /// Both edges of KEY1 to KEY3.
        public static func onKeyEvent(_ handler: @escaping (SlashVibeKeyEvent) -> Void) {
            PluginLinkClient.shared.keyEventHandlers.append(handler)
        }

        public static func onJoystick(_ handler: @escaping (SlashVibeJoystickEvent) -> Void) {
            PluginLinkClient.shared.joystickHandlers.append(handler)
        }

        public static func onVisible(_ handler: @escaping () -> Void) {
            PluginLinkClient.shared.visibleHandlers.append(handler)
        }

        public static func onHidden(_ handler: @escaping () -> Void) {
            PluginLinkClient.shared.hiddenHandlers.append(handler)
        }

        /// The selected row of the first list in the tree changed through joystick up/down.
        public static func onSelect(_ handler: @escaping (Int) -> Void) {
            PluginLinkClient.shared.selectHandlers.append(handler)
        }

        /// The app refused a `displayStart`. The library retries on its own.
        public static func onDenied(_ handler: @escaping (String) -> Void) {
            PluginLinkClient.shared.deniedHandlers.append(handler)
        }

        /// The app ended the display session. `pluginRequested` answers your own `stop()`.
        public static func onStopped(_ handler: @escaping (String) -> Void) {
            PluginLinkClient.shared.stoppedHandlers.append(handler)
        }

        /// A frame or component tree was dropped as invalid.
        public static func onFrameRejected(_ handler: @escaping (String) -> Void) {
            PluginLinkClient.shared.frameRejectedHandlers.append(handler)
        }
    }

    /// The microphone. Independent of the display session.
    public enum Mic {
        /// Ask for one source: `.deviceMic` is the device's own microphone, `.systemMic` is the Mac's
        /// current default input. You hold one subscription at a time; subscribing to the other source
        /// switches it. Idempotent. The library asks again for you while the source is unavailable.
        public static func subscribe(_ origin: SlashVibeMicOrigin) {
            PluginLinkClient.shared.subscribeToMic(origin)
        }

        public static func unsubscribe() { PluginLinkClient.shared.unsubscribeFromMic() }

        public static var subscribed: Bool { PluginLinkClient.shared.micSubscribed }

        /// Source of the active subscription, or nil when not subscribed.
        public static var origin: SlashVibeMicOrigin? { PluginLinkClient.shared.micOrigin }

        /// Format of the audio frames, or nil when not subscribed.
        public static var format: SlashVibeMicFormat? { PluginLinkClient.shared.micFormat }

        /// The app confirmed the subscription: frames are about to arrive. Also fires after a resubscribe.
        public static func onSubscribed(_ handler: @escaping (SlashVibeMicFormat) -> Void) {
            PluginLinkClient.shared.micSubscribedHandlers.append(handler)
        }

        /// `pcm` is 20 ms of 16-bit signed little-endian samples: 640 bytes at 16 kHz mono.
        public static func onFrame(_ handler: @escaping (Data, SlashVibeMicFormat) -> Void) {
            PluginLinkClient.shared.micFrameHandlers.append(handler)
        }

        public static func onDenied(_ handler: @escaping (String) -> Void) {
            PluginLinkClient.shared.micDeniedHandlers.append(handler)
        }

        public static func onStopped(_ handler: @escaping (String) -> Void) {
            PluginLinkClient.shared.micStoppedHandlers.append(handler)
        }
    }

    /// The web page the plugin ships (manifest `page`), shown inside the app.
    public enum Page {
        /// Deliver `data` to the page: its `slashvibe.onMessage` listeners receive it.
        public static func post(_ data: SlashVibeJSON) { PluginLinkClient.shared.post(data) }

        /// Deliver any encodable value; it arrives as JSON.
        public static func post(_ value: some Encodable) throws {
            post(try SlashVibeJSON(encoding: value))
        }

        /// The page called `slashvibe.post(data)`.
        public static func onMessage(_ handler: @escaping (SlashVibeJSON) -> Void) {
            PluginLinkClient.shared.pageMessageHandlers.append(handler)
        }

        /// The page called `slashvibe.post(data)`, decoded as `T`.
        public static func onMessage<T: Decodable>(as type: T.Type, _ handler: @escaping (T) -> Void) {
            PluginLinkClient.shared.pageMessageHandlers.append { message in
                do {
                    handler(try message.decode(as: type))
                } catch {
                    report("a page message did not decode as \(type)", error)
                }
            }
        }
    }

    /// The plugin's entry in the app sidebar.
    public enum Sidebar {
        /// Text next to the plugin. nil or an empty string clears it. The app keeps the first 8 characters.
        public static func setBadge(_ text: String?) { PluginLinkClient.shared.setBadge(text) }
    }

    /// The settings the user edits in the app, written to the config file.
    public enum Config {
        /// Effective value of a key declared in `manifest.json` `config`, or nil.
        public static func get(_ key: String) -> SlashVibeJSON? { PluginLinkClient.shared.config[key] }

        /// Runs for every key whose value changed in the config file. `get` already returns the new value inside it.
        public static func onChange(_ handler: @escaping (SlashVibeConfigChange) -> Void) {
            PluginLinkClient.shared.configChangeHandlers.append(handler)
        }
    }

    public enum Env {
        /// App interface language.
        public static var language: SlashVibeLanguage { PluginLinkClient.shared.language }

        public static func onLanguageChange(_ handler: @escaping (SlashVibeLanguage) -> Void) {
            PluginLinkClient.shared.languageHandlers.append(handler)
        }

        public static var configPath: String? { PluginLinkClient.shared.configFile }

        public static var dataPath: String? { PluginLinkClient.shared.dataDirectory }
    }

    /// The raw protocol, for what the rest of the API does not cover.
    public enum Link {
        /// Every message the app sends, including ops this library does not know.
        public static func onMessage(_ handler: @escaping (SlashVibeHostMessage) -> Void) {
            PluginLinkClient.shared.linkMessageHandlers.append(handler)
        }

        /// Send a raw control message. Queued until `ready`; dropped once the app asked for shutdown.
        public static func send(op: String, fields: [String: SlashVibeJSON] = [:]) {
            PluginLinkClient.shared.sendControl(op, fields)
        }
    }
}

// MARK: - Client

final class PluginLinkClient: NSObject, URLSessionWebSocketDelegate {
    static let shared = PluginLinkClient()

    // Every member is main-thread-only. The calls that change state assert it; the ones that
    // only register a handler rely on plugins registering from activate().

    // Client policy, not protocol rules.

    /// Delay before the first reconnect after an unexpected disconnect, and its cap.
    private static let reconnectFirstDelay: TimeInterval = 1
    private static let reconnectMaxDelay: TimeInterval = 30
    /// Delay before the first retry after a denial, and its cap.
    private static let retryFirstDelay: TimeInterval = 2
    private static let retryMaxDelay: TimeInterval = 30
    /// The device hides the picture 2 s after its last frame; resend the tree well before that.
    private static let keepAliveInterval: TimeInterval = 1
    private static let configPollInterval: TimeInterval = 1
    /// Business messages queued before `ready`; the oldest are dropped beyond this.
    private static let outboxLimit = 256
    /// `deactivate()` gets this long before the process exits without it; the app sends SIGKILL at 5 s.
    private static let deactivateBudget: TimeInterval = 4
    /// A client that breaks the same rule on every connection would flap forever, because the reconnect
    /// delay resets on every `ready`. Exit instead: the app restarts the plugin with growing backoff.
    private static let maxViolationsInARow = 3
    private static let protocolVersion = 1
    private static let frameOp: UInt8 = 0x01
    private static let micOp: UInt8 = 0x02
    private static let speakerOp: UInt8 = 0x03

    private let webSocketURL: String
    private let token: String
    let configFile: String?
    let dataDirectory: String?
    private let context: SlashVibeContext
    private var session: URLSession!
    private var signalSources: [DispatchSourceSignal] = []

    private var plugin: SlashVibeExtension?
    private var activated = false
    private var task: URLSessionWebSocketTask?
    /// Identifies the connection that callbacks and send completions belong to.
    private var connectionID = 0
    private var helloAcked = false
    var readySent = false
    private var stopping = false
    /// Set when reconnecting cannot help: only relaunching the plugin with a new token can.
    private var givingUp = false
    private var reconnectAttempt = 0
    private var violationsInARow = 0
    private var reconnectTimer: Timer?
    private(set) var advertisedCapabilities: Set<String> = []
    private var outbox: [String] = []
    private var warned: Set<String> = []
    /// Frames waiting to be written. Text and binary share one queue so that their order is kept.
    private var sendQueue: [URLSessionWebSocketTask.Message] = []
    private var sending = false

    var language = SlashVibeLanguage.english
    var config: [String: SlashVibeJSON] = [:]
    private var configProblem: String?

    private var displayWanted = false
    private var displayActive = false
    private var displayPending = false
    private var displayTree: SlashVibeViewNode?
    private var requestedFps: Int?
    var displayParameters: SlashVibeDisplayParameters?
    private var displayRetryDelay = PluginLinkClient.retryFirstDelay
    private var displayRetryTimer: Timer?
    private var keepAliveTimer: Timer?
    /// The row the joystick picked, and the `selected` the plugin last declared, per list.
    private var pickedRows: [String: Int] = [:]
    private var declaredRows: [String: Int] = [:]
    private var lastDirection: SlashVibeJoystickEvent.Direction = .center

    private var micWanted = false
    /// The source the plugin asked for; meaningful only while `micWanted`.
    private var micWantedOrigin: SlashVibeMicOrigin?
    var micSubscribed = false
    /// The source of the active subscription; nil when not subscribed.
    var micOrigin: SlashVibeMicOrigin?
    var micFormat: SlashVibeMicFormat?
    private var micRetryDelay = PluginLinkClient.retryFirstDelay
    private var micRetryTimer: Timer?

    var readyHandlers: [() -> Void] = []
    var hostErrorHandlers: [(SlashVibeHostError) -> Void] = []
    var visibleHandlers: [() -> Void] = []
    var hiddenHandlers: [() -> Void] = []
    var keyHandlers: [(SlashVibeKey) -> Void] = []
    var keyEventHandlers: [(SlashVibeKeyEvent) -> Void] = []
    var joystickHandlers: [(SlashVibeJoystickEvent) -> Void] = []
    var selectHandlers: [(Int) -> Void] = []
    var deniedHandlers: [(String) -> Void] = []
    var stoppedHandlers: [(String) -> Void] = []
    var frameRejectedHandlers: [(String) -> Void] = []
    var micSubscribedHandlers: [(SlashVibeMicFormat) -> Void] = []
    var micFrameHandlers: [(Data, SlashVibeMicFormat) -> Void] = []
    var micDeniedHandlers: [(String) -> Void] = []
    var micStoppedHandlers: [(String) -> Void] = []
    var pageMessageHandlers: [(SlashVibeJSON) -> Void] = []
    var configChangeHandlers: [(SlashVibeConfigChange) -> Void] = []
    var languageHandlers: [(SlashVibeLanguage) -> Void] = []
    var linkMessageHandlers: [(SlashVibeHostMessage) -> Void] = []

    private static func requiredEnvironment(_ name: String) -> String {
        guard let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else {
            writeLine("slashvibe: this plugin must be started by the SlashVibe app (\(name) is not set)", to: stderr)
            exit(1)
        }
        return value
    }

    private static func readObject(atPath path: String) -> Result<[String: SlashVibeJSON], Error> {
        guard let data = FileManager.default.contents(atPath: path) else {
            return .failure(FileProblem(reason: "no such file", path: path))
        }
        do {
            guard case .object(let fields) = try JSONDecoder().decode(SlashVibeJSON.self, from: data) else {
                throw FileProblem(reason: "the file does not contain a JSON object", path: path)
            }
            return .success(fields)
        } catch {
            return .failure(error)
        }
    }

    private override init() {
        webSocketURL = Self.requiredEnvironment("SLASHVIBE_PLUGIN_WS_URL")
        token = Self.requiredEnvironment("SLASHVIBE_PLUGIN_TOKEN")
        let environment = ProcessInfo.processInfo.environment
        configFile = environment["SLASHVIBE_PLUGIN_CONFIG"].flatMap { $0.isEmpty ? nil : $0 }
        dataDirectory = environment["SLASHVIBE_PLUGIN_DATA"].flatMap { $0.isEmpty ? nil : $0 }
        language = environment["SLASHVIBE_PLUGIN_LANGUAGE"] == "zh-Hans" ? .simplifiedChinese : .english
        var stored: [String: SlashVibeJSON] = [:]
        var stateFile: String?
        if let dataDirectory {
            let file = dataDirectory + "/state.json"
            // No state file yet is the normal case on the first launch.
            if case .success(let fields) = Self.readObject(atPath: file) {
                stored = fields
                stateFile = file
            } else {
                stateFile = file
            }
        }
        context = SlashVibeContext(dataPath: dataDirectory, state: SlashVibeState(values: stored, file: stateFile))
        super.init()
        if let configFile {
            switch Self.readObject(atPath: configFile) {
            case .success(let fields): config = fields
            case .failure(let error):
                report("could not read the config file", error)
                configProblem = error.localizedDescription
            }
        }
        // Completion handlers run on the delegate queue: the main queue keeps every callback on the main thread.
        session = URLSession(configuration: URLSessionConfiguration.default, delegate: self, delegateQueue: .main)
    }

    // MARK: Lifecycle

    func run(_ plugin: SlashVibeExtension) -> Never {
        dispatchPrecondition(condition: .onQueue(.main))
        self.plugin = plugin
        installSignalHandlers()
        if configFile != nil {
            let timer = Timer(timeInterval: Self.configPollInterval, repeats: true) { [weak self] _ in self?.pollConfig() }
            RunLoop.main.add(timer, forMode: .default)
        }
        connect()
        RunLoop.main.run()
        preconditionFailure("the main run loop stopped")
    }

    private func installSignalHandlers() {
        for number in [SIGTERM, SIGINT] {
            // The default action would end the process before deactivate() ran.
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in self?.finish(0) }
            source.resume()
            signalSources.append(source)
        }
    }

    private func connect() {
        helloAcked = false
        readySent = false
        connectionID += 1
        guard let url = URL(string: webSocketURL) else {
            writeLine("slashvibe: SLASHVIBE_PLUGIN_WS_URL is not a URL: \(webSocketURL)", to: stderr)
            exit(1)
        }
        let current = session.webSocketTask(with: url)
        task = current
        current.resume()
        receiveLoop(current)
    }

    private func receiveLoop(_ current: URLSessionWebSocketTask) {
        current.receive { [weak self] result in
            dispatchPrecondition(condition: .onQueue(.main))
            // A newer connection may already have replaced this one.
            guard let self, current === self.task else { return }
            switch result {
            case .failure:
                self.connectionClosed()
            case .success(.string(let text)):
                if let message = SlashVibeHostMessage(text) { self.handle(message) }
                self.receiveLoop(current)
            case .success(.data(let data)):
                self.handleBinary(data)
                self.receiveLoop(current)
            default:
                self.receiveLoop(current)
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard webSocketTask === task else { return }
        // hello is the first frame of every connection.
        sendNow(wire("hello", ["protocolVersion": .number(Double(Self.protocolVersion)), "token": .string(token)]))
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard webSocketTask === task else { return }
        connectionClosed()
    }

    private func connectionClosed() {
        task = nil
        connectionID += 1
        helloAcked = false
        readySent = false
        sending = false
        sendQueue.removeAll()
        // A real disconnect ends the display session and the microphone subscription.
        endSessionLocally()
        setMicSubscribed(false)
        if stopping { return }
        if givingUp {
            // The app relaunches an enabled plugin, with a fresh token.
            finish(1)
        }
        let delay = min(Self.reconnectFirstDelay * pow(2, Double(reconnectAttempt)), Self.reconnectMaxDelay)
        reconnectAttempt += 1
        reconnectTimer?.invalidate()
        reconnectTimer = scheduled(after: delay) { [weak self] in
            self?.reconnectTimer = nil
            self?.connect()
        }
    }

    private func finish(_ exitCode: Int32) -> Never {
        stopping = true
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        endSessionLocally()
        micWanted = false
        micRetryTimer?.invalidate()
        micRetryTimer = nil
        let current = task
        task = nil
        connectionID += 1
        sending = false
        sendQueue.removeAll()
        current?.cancel(with: .goingAway, reason: nil)
        if activated, let plugin {
            // deactivate() runs on the main thread: only another thread can end a hang.
            let watchdog = DispatchWorkItem { exit(exitCode) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.deactivateBudget, execute: watchdog)
            plugin.deactivate()
            watchdog.cancel()
        }
        fflush(stdout)
        fflush(stderr)
        exit(exitCode)
    }

    private func scheduled(after delay: TimeInterval, _ block: @escaping () -> Void) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in block() }
        RunLoop.main.add(timer, forMode: .default)
        return timer
    }

    private func warnOnce(_ id: String, _ message: String) {
        guard !warned.contains(id) else { return }
        warned.insert(id)
        log(message, level: .warning)
    }

    func log(_ message: String, level: SlashVibeLogLevel) {
        let label = level == .warning ? "warn" : level.rawValue
        writeLine("[\(label)] \(message)", to: level == .debug || level == .info ? stdout : stderr)
    }

    // MARK: Sending

    private func json<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) else {
            preconditionFailure("a message built out of JSON values is always encodable")
        }
        return text
    }

    private func wire(_ op: String, _ fields: [String: SlashVibeJSON] = [:]) -> String {
        var message = fields
        message["op"] = .string(op)
        return json(SlashVibeJSON.object(message))
    }

    /// Queued until `ready`; dropped once the app asked for shutdown.
    private func send(_ text: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !stopping else { return }
        if readySent, task != nil {
            sendNow(text)
            return
        }
        if outbox.count >= Self.outboxLimit {
            outbox.removeFirst()
            warnOnce("outbox", "more than \(Self.outboxLimit) messages are waiting for the connection; dropping the oldest")
        }
        outbox.append(text)
    }

    func sendControl(_ op: String, _ fields: [String: SlashVibeJSON] = [:]) {
        send(wire(op, fields))
    }

    private func sendNow(_ text: String) {
        sendQueue.append(.string(text))
        drainSendQueue()
    }

    private func sendBinary(op byte: UInt8, _ payload: Data) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !stopping, readySent, task != nil else { return }
        var frame = Data([byte])
        frame.append(payload)
        sendQueue.append(.data(frame))
        drainSendQueue()
    }

    /// One frame in flight at a time: its completion is what guarantees the order on the wire.
    private func drainSendQueue() {
        guard !sending, !sendQueue.isEmpty, let current = task else { return }
        sending = true
        let message = sendQueue.removeFirst()
        let id = connectionID
        current.send(message) { [weak self] _ in
            dispatchPrecondition(condition: .onQueue(.main))
            // The connection this frame belonged to is gone; its successor owns the queue now.
            guard let self, id == self.connectionID else { return }
            self.sending = false
            self.drainSendQueue()
        }
    }

    // MARK: Host messages

    private func handle(_ message: SlashVibeHostMessage) {
        linkMessageHandlers.forEach { $0(message) }
        switch message.op {
        case "helloAck": acknowledge(message)
        case "ping":
            // A ping means the app has considered this connection healthy for a whole interval.
            violationsInARow = 0
            sendControl("pong")
        case "shutdown": finish(0)
        case "error": hostError(message)
        case "displayAvailable": displayBecameAvailable()
        case "displayStarted": displayStarted(message)
        case "displayStartDenied": displayDenied(message.string("reason") ?? "")
        case "displayStopped": displayStopped(message.string("reason") ?? "")
        case "displayFrameRejected": frameRejected(message.string("reason") ?? "")
        case "joystickState": joystickState(message)
        case "keyState": keyState(message)
        case "micSubscribed": micWasSubscribed(message)
        case "micSubscribeDenied": micEnded(message.string("reason") ?? "", denied: true)
        case "micStopped": micEnded(message.string("reason") ?? "", denied: false)
        case "pageMessage": pageMessageHandlers.forEach { $0(message.fields["data"] ?? .null) }
        case "languageChanged": languageChanged(message)
        default:
            // An unknown op comes from a newer app.
            break
        }
    }

    private func acknowledge(_ message: SlashVibeHostMessage) {
        guard !helloAcked else { return }
        helloAcked = true
        if case .array(let list)? = message.fields["capabilities"] {
            advertisedCapabilities = Set(list.compactMap(\.stringValue))
        } else {
            // Absent or null means an older app that supports nothing.
            advertisedCapabilities = []
        }
        if !activated {
            activated = true
            plugin?.activate(context)
        }
        // ready must follow helloAck and precede every business message, so it does not go
        // through send(), which would queue it behind the messages waiting for readiness.
        sendNow(wire("ready"))
        readySent = true
        reconnectAttempt = 0
        let queued = outbox
        outbox = []
        queued.forEach(sendNow)
        requestDisplay()
        requestMic()
        readyHandlers.forEach { $0() }
    }

    private func hostError(_ message: SlashVibeHostMessage) {
        let error = SlashVibeHostError(code: message.string("code") ?? "", message: message.string("message") ?? "")
        writeLine("[slashvibe] the app is closing the connection: \(error.code): \(error.message)", to: stderr)
        hostErrorHandlers.forEach { $0(error) }
        guard error.code == SlashVibeHostError.invalidMessage else {
            givingUp = true
            return
        }
        violationsInARow += 1
        if violationsInARow >= Self.maxViolationsInARow {
            writeLine(
                "[slashvibe] \(violationsInARow) protocol violations in a row; exiting instead of reconnecting again",
                to: stderr)
            givingUp = true
        }
    }

    private func handleBinary(_ frame: Data) {
        // Any other op byte comes from a newer app.
        guard frame.count > 1, frame.first == Self.micOp, micSubscribed, let format = micFormat else { return }
        micFrameHandlers.forEach { $0(Data(frame.dropFirst()), format) }
    }

    // MARK: Display session

    private func requestDisplay() {
        guard !stopping, readySent, displayWanted, !displayActive, !displayPending, task != nil else { return }
        guard advertisedCapabilities.contains("display") else {
            warnOnce("display", "this version of the app does not offer the device display")
            return
        }
        displayPending = true
        sendControl("displayStart", requestedFps.map { ["fps": SlashVibeJSON.number(Double($0))] } ?? [:])
    }

    /// Asks for the screen to send pixel frames; `render` asks for it to send a component tree.
    func startDisplay(fps: Int?) {
        dispatchPrecondition(condition: .onQueue(.main))
        if let fps, ![15, 30, 45, 60].contains(fps) {
            // Any other value closes the connection.
            writeLine("[slashvibe] device.start(fps: \(fps)) was ignored: the frame rate must be 15, 30, 45 or 60", to: stderr)
            return
        }
        requestedFps = fps
        displayWanted = true
        requestDisplay()
    }

    private func scheduleDisplayRetry() {
        guard !stopping, displayWanted, displayRetryTimer == nil else { return }
        let delay = displayRetryDelay
        displayRetryDelay = min(displayRetryDelay * 2, Self.retryMaxDelay)
        displayRetryTimer = scheduled(after: delay) { [weak self] in
            self?.displayRetryTimer = nil
            self?.requestDisplay()
        }
    }

    private func stopKeepAlive() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
    }

    private func startKeepAlive() {
        stopKeepAlive()
        let timer = Timer(timeInterval: Self.keepAliveInterval, repeats: true) { [weak self] _ in self?.pushView() }
        RunLoop.main.add(timer, forMode: .default)
        keepAliveTimer = timer
    }

    private func pushView() {
        guard !stopping, displayActive, let tree = displayTree, task != nil,
              advertisedCapabilities.contains("view") else { return }
        sendNow("{\"op\":\"displayView\",\"tree\":\(json(withSelection(tree)))}")
    }

    func render(_ tree: SlashVibeViewNode) {
        dispatchPrecondition(condition: .onQueue(.main))
        displayTree = tree
        displayWanted = true
        if displayActive {
            pushView()
            startKeepAlive()
        } else {
            requestDisplay()
        }
    }

    func stopDisplay() {
        dispatchPrecondition(condition: .onQueue(.main))
        displayWanted = false
        displayTree = nil
        requestedFps = nil
        displayPending = false
        guard displayActive else {
            displayRetryTimer?.invalidate()
            displayRetryTimer = nil
            return
        }
        endSessionLocally()
        sendControl("displayStop")
    }

    func sendFrame(jpeg: Data) {
        guard !stopping, displayActive, task != nil else { return }
        if let parameters = displayParameters, jpeg.count > parameters.maxFrameBytes {
            log("frame dropped: \(jpeg.count) bytes is over the \(parameters.maxFrameBytes)-byte limit", level: .error)
            return
        }
        guard advertisedCapabilities.contains("display") else { return }
        sendBinary(op: Self.frameOp, jpeg)
    }

    func sendSpeaker(pcm: Data) {
        guard !stopping, displayActive, task != nil else { return }
        guard advertisedCapabilities.contains("speaker") else {
            warnOnce("speaker", "this version of the app does not offer the device speaker")
            return
        }
        sendBinary(op: Self.speakerOp, pcm)
    }

    private func displayStarted(_ message: SlashVibeHostMessage) {
        displayPending = false
        // stop() arrived while the request was in flight: hand the session straight back.
        guard displayWanted, !stopping else {
            sendControl("displayStop")
            return
        }
        displayActive = true
        displayParameters = SlashVibeDisplayParameters(
            width: message.int("width") ?? 0,
            height: message.int("height") ?? 0,
            logicalWidth: message.int("logicalWidth") ?? 0,
            logicalHeight: message.int("logicalHeight") ?? 0,
            format: message.string("format") ?? "",
            maxFrameBytes: message.int("maxFrameBytes") ?? 0,
            fps: message.int("fps") ?? 0)
        displayRetryTimer?.invalidate()
        displayRetryTimer = nil
        displayRetryDelay = Self.retryFirstDelay
        if displayTree != nil {
            // Checked here, not in render(): a tree may be rendered before the handshake says what the app supports.
            if advertisedCapabilities.contains("view") {
                pushView()
                startKeepAlive()
            } else {
                warnOnce("view", "this version of the app cannot draw component trees; send pixel frames instead")
            }
        }
        visibleHandlers.forEach { $0() }
    }

    private func displayDenied(_ reason: String) {
        displayPending = false
        deniedHandlers.forEach { $0(reason) }
        scheduleDisplayRetry()
    }

    private func displayStopped(_ reason: String) {
        let wasActive = displayActive
        displayPending = false
        displayActive = false
        displayParameters = nil
        displayRetryTimer?.invalidate()
        displayRetryTimer = nil
        stopKeepAlive()
        stoppedHandlers.forEach { $0(reason) }
        if wasActive { hiddenHandlers.forEach { $0() } }
        // The plugin asked for this, or the app is quitting: nothing to retry.
        // Switched away: the user picked another display source and retrying
        // only earns busy. `displayAvailable` fires when this plugin is
        // selected again.
        guard reason != "pluginRequested", reason != "hostStopping", reason != "switched" else { return }
        scheduleDisplayRetry()
    }

    private func displayBecameAvailable() {
        guard !displayActive, !displayPending else { return }
        displayRetryTimer?.invalidate()
        displayRetryTimer = nil
        displayRetryDelay = Self.retryFirstDelay
        requestDisplay()
    }

    private func frameRejected(_ reason: String) {
        log("display frame rejected: \(reason)", level: .error)
        frameRejectedHandlers.forEach { $0(reason) }
    }

    /// Ends the session on this side without waiting for the app: the plugin called stop(), or the app is gone.
    private func endSessionLocally() {
        let wasActive = displayActive
        displayPending = false
        displayActive = false
        displayParameters = nil
        displayRetryTimer?.invalidate()
        displayRetryTimer = nil
        displayRetryDelay = Self.retryFirstDelay
        stopKeepAlive()
        if wasActive { hiddenHandlers.forEach { $0() } }
    }

    // MARK: Component-tree selection

    private func listKey(_ path: [Int]) -> String {
        path.map(String.init).joined(separator: ".")
    }

    /// The first list in reading order, with the path of stack children that leads to it.
    private func firstList(in node: SlashVibeViewNode, trail: [Int] = []) -> (path: [Int], count: Int, selected: Int?)? {
        switch node {
        case .list(let items, let selected):
            return (trail, items.count, selected)
        case .stack(_, _, let children):
            for (index, child) in children.enumerated() {
                if let found = firstList(in: child, trail: trail + [index]) { return found }
            }
            return nil
        default:
            return nil
        }
    }

    private func selecting(_ row: Int, in node: SlashVibeViewNode, at path: ArraySlice<Int>) -> SlashVibeViewNode {
        guard let index = path.first else {
            if case .list(let items, _) = node { return .list(items: items, selected: row) }
            return node
        }
        guard case .stack(let axis, let spacing, var children) = node, index < children.count else { return node }
        children[index] = selecting(row, in: children[index], at: path.dropFirst())
        return .stack(axis: axis, spacing: spacing, children: children)
    }

    /// The tree with its first list on the row the joystick picked, or on the row the plugin declared.
    private func withSelection(_ tree: SlashVibeViewNode) -> SlashVibeViewNode {
        guard let list = firstList(in: tree) else { return tree }
        let key = listKey(list.path)
        // A tree that repeats the `selected` the plugin already declared is the same tree resent: the row
        // the joystick moved to must survive it. A new value means the plugin moved the selection itself.
        if let declared = list.selected, declared != declaredRows[key] {
            declaredRows[key] = declared
            pickedRows[key] = declared
        }
        guard list.count > 0 else { return tree }
        let row = min(max(pickedRows[key] ?? 0, 0), list.count - 1)
        pickedRows[key] = row
        return list.selected == row ? tree : selecting(row, in: tree, at: list.path[...])
    }

    private func moveSelection(_ delta: Int) -> Bool {
        guard let tree = displayTree, let list = firstList(in: tree) else { return false }
        guard list.count > 0 else { return true }
        let key = listKey(list.path)
        let current = pickedRows[key] ?? 0
        let next = min(max(current + delta, 0), list.count - 1)
        guard next != current else { return true }
        pickedRows[key] = next
        pushView()
        selectHandlers.forEach { $0(next) }
        return true
    }

    // MARK: Input

    private func keyState(_ message: SlashVibeHostMessage) {
        guard let key = message.int("key"), let sequence = message.int("sequence"),
              let eventTimeMs = message.int("eventTimeMs"), let generation = message.int("generation") else { return }
        let event = SlashVibeKeyEvent(key: key, pressed: message.flag("pressed"), sequence: sequence,
                                      eventTimeMs: eventTimeMs, generation: generation)
        keyEventHandlers.forEach { $0(event) }
        guard !event.pressed, let click = SlashVibeKey(rawValue: "KEY\(key)") else { return }
        keyHandlers.forEach { $0(click) }
    }

    private func joystickState(_ message: SlashVibeHostMessage) {
        guard let sequence = message.int("sequence"), let eventTimeMs = message.int("eventTimeMs"),
              let generation = message.int("generation") else { return }
        let event = SlashVibeJoystickEvent(
            direction: message.string("direction").flatMap(SlashVibeJoystickEvent.Direction.init(rawValue:)),
            reset: message.flag("reset"),
            sequence: sequence,
            eventTimeMs: eventTimeMs,
            generation: generation)
        joystickHandlers.forEach { $0(event) }
        if event.reset {
            lastDirection = .center
            return
        }
        guard let direction = event.direction, direction != lastDirection else { return }
        lastDirection = direction
        guard direction != .center else { return }
        // With a list on the screen, up and down move its selection instead of becoming clicks.
        if direction == .up || direction == .down, moveSelection(direction == .up ? -1 : 1) { return }
        guard let click = SlashVibeKey(rawValue: direction.rawValue.uppercased()) else { return }
        keyHandlers.forEach { $0(click) }
    }

    // MARK: Microphone

    func subscribeToMic(_ origin: SlashVibeMicOrigin) {
        dispatchPrecondition(condition: .onQueue(.main))
        let switches = micSubscribed && micWantedOrigin != origin
        micWanted = true
        micWantedOrigin = origin
        // A plugin holds one subscription: the app moves it to the new source and answers again.
        if switches { sendMicSubscribe(origin) } else { requestMic() }
    }

    func unsubscribeFromMic() {
        dispatchPrecondition(condition: .onQueue(.main))
        micWanted = false
        micRetryTimer?.invalidate()
        micRetryTimer = nil
        micRetryDelay = Self.retryFirstDelay
        if micSubscribed { sendControl("micUnsubscribe") }
        setMicSubscribed(false)
    }

    private func requestMic() {
        guard !stopping, readySent, micWanted, !micSubscribed, task != nil, let origin = micWantedOrigin
        else { return }
        guard advertisedCapabilities.contains("mic") else {
            warnOnce("mic", "this version of the app does not offer a microphone")
            return
        }
        sendMicSubscribe(origin)
    }

    private func sendMicSubscribe(_ origin: SlashVibeMicOrigin) {
        sendControl("micSubscribe", ["source": .string(origin.rawValue)])
    }

    private func scheduleMicRetry() {
        guard !stopping, micWanted, micRetryTimer == nil else { return }
        let delay = micRetryDelay
        micRetryDelay = min(micRetryDelay * 2, Self.retryMaxDelay)
        micRetryTimer = scheduled(after: delay) { [weak self] in
            self?.micRetryTimer = nil
            self?.requestMic()
        }
    }

    private func setMicSubscribed(_ value: Bool) {
        micSubscribed = value
        if !value {
            micOrigin = nil
            micFormat = nil
        }
    }

    private func micWasSubscribed(_ message: SlashVibeHostMessage) {
        micRetryTimer?.invalidate()
        micRetryTimer = nil
        micRetryDelay = Self.retryFirstDelay
        // unsubscribe() arrived while the request was in flight: give the subscription straight back.
        guard micWanted, !stopping else {
            sendControl("micUnsubscribe")
            return
        }
        // subscribe(otherSource) arrived while the request was in flight: move to the source asked for now.
        let confirmed = SlashVibeMicOrigin(rawValue: message.string("source") ?? "")
        if confirmed != micWantedOrigin, let origin = micWantedOrigin {
            sendMicSubscribe(origin)
            return
        }
        let format = SlashVibeMicFormat(sampleRate: message.int("sampleRate") ?? 0,
                                        channels: message.int("channels") ?? 0,
                                        encoding: message.string("encoding") ?? "")
        micSubscribed = true
        micOrigin = confirmed
        micFormat = format
        micSubscribedHandlers.forEach { $0(format) }
    }

    private func micEnded(_ reason: String, denied: Bool) {
        setMicSubscribed(false)
        (denied ? micDeniedHandlers : micStoppedHandlers).forEach { $0(reason) }
        scheduleMicRetry()
    }

    // MARK: Config, language, page

    private func pollConfig() {
        guard let configFile else { return }
        switch Self.readObject(atPath: configFile) {
        case .failure(let error):
            // Reported once per distinct problem: polling runs every second.
            if configProblem != error.localizedDescription {
                configProblem = error.localizedDescription
                report("could not read the config file", error)
            }
        case .success(let fields):
            configProblem = nil
            let previous = config
            guard previous != fields else { return }
            // Listeners read the new values while they are being told about the change.
            config = fields
            for key in Set(previous.keys).union(fields.keys) where previous[key] != fields[key] {
                configChangeHandlers.forEach { $0(SlashVibeConfigChange(key: key, value: fields[key])) }
            }
        }
    }

    private func languageChanged(_ message: SlashVibeHostMessage) {
        language = SlashVibeLanguage(rawValue: message.string("language") ?? "") ?? .english
        languageHandlers.forEach { $0(language) }
    }

    func post(_ data: SlashVibeJSON) {
        sendControl("pagePost", ["data": data])
    }

    func setBadge(_ text: String?) {
        sendControl("badge", ["text": text.map(SlashVibeJSON.string) ?? .null])
    }
}
