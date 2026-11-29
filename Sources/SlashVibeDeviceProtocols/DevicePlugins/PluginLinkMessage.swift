import Foundation

/// PluginLink message: one JSON per WS text frame, discriminated by the top-level `op`; the payload fields and
/// `op` are flattened at the same level. A decode error is a protocol-level error: the host replies `invalidMessage` and disconnects.
/// Contract: docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md "Message catalog".
public enum PluginLinkMessage: Equatable, Sendable {
    case hello(PluginLinkHello)
    case helloAck(PluginLinkHelloAck)
    case error(PluginLinkErrorPayload)
    case ready(PluginLinkReady)
    case shutdown(PluginLinkShutdown)
    case ping(PluginLinkPing)
    case pong(PluginLinkPong)
    case displayAvailable(PluginLinkDisplayAvailable)
    case displayStart(PluginLinkDisplayStart)
    case displayStartDenied(PluginLinkDisplayStartDenied)
    case displayStarted(PluginLinkDisplayStarted)
    case displayStop(PluginLinkDisplayStop)
    case displayStopped(PluginLinkDisplayStopped)
    case displayFrameRejected(PluginLinkDisplayFrameRejected)
    case joystickState(PluginLinkJoystickState)
    case keyState(PluginLinkKeyState)
    case micSubscribe(PluginLinkMicSubscribe)
    case micUnsubscribe(PluginLinkMicUnsubscribe)
    case micSubscribed(PluginLinkMicSubscribed)
    case micSubscribeDenied(PluginLinkMicSubscribeDenied)
    case micStopped(PluginLinkMicStopped)
    case pagePost(PluginLinkPagePost)
    case pageMessage(PluginLinkPageMessage)
    case badge(PluginLinkBadge)
    case displayView(PluginLinkDisplayView)
    case languageChanged(PluginLinkLanguageChanged)
}

public enum PluginLinkMessageError: Error, Equatable, Sendable {
    case missingOp
    case unknownOp(String)
    case invalidPayload(String)
}

extension PluginLinkMessage: Codable {
    private enum Op {
        static let hello = "hello"
        static let helloAck = "helloAck"
        static let error = "error"
        static let ready = "ready"
        static let shutdown = "shutdown"
        static let ping = "ping"
        static let pong = "pong"
        static let displayAvailable = "displayAvailable"
        static let displayStart = "displayStart"
        static let displayStartDenied = "displayStartDenied"
        static let displayStarted = "displayStarted"
        static let displayStop = "displayStop"
        static let displayStopped = "displayStopped"
        static let displayFrameRejected = "displayFrameRejected"
        static let joystickState = "joystickState"
        static let keyState = "keyState"
        static let micSubscribe = "micSubscribe"
        static let micUnsubscribe = "micUnsubscribe"
        static let micSubscribed = "micSubscribed"
        static let micSubscribeDenied = "micSubscribeDenied"
        static let micStopped = "micStopped"
        static let pagePost = "pagePost"
        static let pageMessage = "pageMessage"
        static let badge = "badge"
        static let displayView = "displayView"
        static let languageChanged = "languageChanged"
    }

    private enum CodingKeys: String, CodingKey {
        case op
    }

    public init(from decoder: any Decoder) throws {
        let op: String?
        do {
            // Bad JSON throws a native DecodingError when the container is fetched; it is folded into invalidPayload.
            let container = try decoder.container(keyedBy: CodingKeys.self)
            op = try container.decodeIfPresent(String.self, forKey: .op)
        } catch {
            throw PluginLinkMessageError.invalidPayload(String(describing: error))
        }
        guard let op else {
            throw PluginLinkMessageError.missingOp
        }
        do {
            switch op {
            case Op.hello:
                // The payload has its own CodingKeys and decodes the flattened fields through the same decoder;
                // JSONDecoder returns the same storage when a container is fetched repeatedly from the same Decoder.
                self = .hello(try PluginLinkHello(from: decoder))
            case Op.helloAck:
                self = .helloAck(try PluginLinkHelloAck(from: decoder))
            case Op.error:
                self = .error(try PluginLinkErrorPayload(from: decoder))
            case Op.ready:
                self = .ready(try PluginLinkReady(from: decoder))
            case Op.shutdown:
                self = .shutdown(try PluginLinkShutdown(from: decoder))
            case Op.ping:
                self = .ping(try PluginLinkPing(from: decoder))
            case Op.pong:
                self = .pong(try PluginLinkPong(from: decoder))
            case Op.displayAvailable:
                self = .displayAvailable(try PluginLinkDisplayAvailable(from: decoder))
            case Op.displayStart:
                self = .displayStart(try PluginLinkDisplayStart(from: decoder))
            case Op.displayStartDenied:
                self = .displayStartDenied(try PluginLinkDisplayStartDenied(from: decoder))
            case Op.displayStarted:
                self = .displayStarted(try PluginLinkDisplayStarted(from: decoder))
            case Op.displayStop:
                self = .displayStop(try PluginLinkDisplayStop(from: decoder))
            case Op.displayStopped:
                self = .displayStopped(try PluginLinkDisplayStopped(from: decoder))
            case Op.displayFrameRejected:
                self = .displayFrameRejected(try PluginLinkDisplayFrameRejected(from: decoder))
            case Op.joystickState:
                self = .joystickState(try PluginLinkJoystickState(from: decoder))
            case Op.keyState:
                self = .keyState(try PluginLinkKeyState(from: decoder))
            case Op.micSubscribe:
                self = .micSubscribe(try PluginLinkMicSubscribe(from: decoder))
            case Op.micUnsubscribe:
                self = .micUnsubscribe(try PluginLinkMicUnsubscribe(from: decoder))
            case Op.micSubscribed:
                self = .micSubscribed(try PluginLinkMicSubscribed(from: decoder))
            case Op.micSubscribeDenied:
                self = .micSubscribeDenied(try PluginLinkMicSubscribeDenied(from: decoder))
            case Op.micStopped:
                self = .micStopped(try PluginLinkMicStopped(from: decoder))
            case Op.pagePost:
                self = .pagePost(try PluginLinkPagePost(from: decoder))
            case Op.pageMessage:
                self = .pageMessage(try PluginLinkPageMessage(from: decoder))
            case Op.badge:
                self = .badge(try PluginLinkBadge(from: decoder))
            case Op.displayView:
                self = .displayView(try PluginLinkDisplayView(from: decoder))
            case Op.languageChanged:
                self = .languageChanged(try PluginLinkLanguageChanged(from: decoder))
            default:
                throw PluginLinkMessageError.unknownOp(op)
            }
        } catch let error as PluginLinkMessageError {
            throw error
        } catch {
            throw PluginLinkMessageError.invalidPayload(String(describing: error))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .hello(let payload):
            try container.encode(Op.hello, forKey: .op)
            try payload.encode(to: encoder)
        case .helloAck(let payload):
            try container.encode(Op.helloAck, forKey: .op)
            try payload.encode(to: encoder)
        case .error(let payload):
            try container.encode(Op.error, forKey: .op)
            try payload.encode(to: encoder)
        case .ready(let payload):
            try container.encode(Op.ready, forKey: .op)
            try payload.encode(to: encoder)
        case .shutdown(let payload):
            try container.encode(Op.shutdown, forKey: .op)
            try payload.encode(to: encoder)
        case .ping(let payload):
            try container.encode(Op.ping, forKey: .op)
            try payload.encode(to: encoder)
        case .pong(let payload):
            try container.encode(Op.pong, forKey: .op)
            try payload.encode(to: encoder)
        case .displayAvailable(let payload):
            try container.encode(Op.displayAvailable, forKey: .op)
            try payload.encode(to: encoder)
        case .displayStart(let payload):
            try container.encode(Op.displayStart, forKey: .op)
            try payload.encode(to: encoder)
        case .displayStartDenied(let payload):
            try container.encode(Op.displayStartDenied, forKey: .op)
            try payload.encode(to: encoder)
        case .displayStarted(let payload):
            try container.encode(Op.displayStarted, forKey: .op)
            try payload.encode(to: encoder)
        case .displayStop(let payload):
            try container.encode(Op.displayStop, forKey: .op)
            try payload.encode(to: encoder)
        case .displayStopped(let payload):
            try container.encode(Op.displayStopped, forKey: .op)
            try payload.encode(to: encoder)
        case .displayFrameRejected(let payload):
            try container.encode(Op.displayFrameRejected, forKey: .op)
            try payload.encode(to: encoder)
        case .joystickState(let payload):
            try container.encode(Op.joystickState, forKey: .op)
            try payload.encode(to: encoder)
        case .keyState(let payload):
            try container.encode(Op.keyState, forKey: .op)
            try payload.encode(to: encoder)
        case .micSubscribe(let payload):
            try container.encode(Op.micSubscribe, forKey: .op)
            try payload.encode(to: encoder)
        case .micUnsubscribe(let payload):
            try container.encode(Op.micUnsubscribe, forKey: .op)
            try payload.encode(to: encoder)
        case .micSubscribed(let payload):
            try container.encode(Op.micSubscribed, forKey: .op)
            try payload.encode(to: encoder)
        case .micSubscribeDenied(let payload):
            try container.encode(Op.micSubscribeDenied, forKey: .op)
            try payload.encode(to: encoder)
        case .micStopped(let payload):
            try container.encode(Op.micStopped, forKey: .op)
            try payload.encode(to: encoder)
        case .pagePost(let payload):
            try container.encode(Op.pagePost, forKey: .op)
            try payload.encode(to: encoder)
        case .pageMessage(let payload):
            try container.encode(Op.pageMessage, forKey: .op)
            try payload.encode(to: encoder)
        case .badge(let payload):
            try container.encode(Op.badge, forKey: .op)
            try payload.encode(to: encoder)
        case .displayView(let payload):
            try container.encode(Op.displayView, forKey: .op)
            try payload.encode(to: encoder)
        case .languageChanged(let payload):
            try container.encode(Op.languageChanged, forKey: .op)
            try payload.encode(to: encoder)
        }
    }
}
