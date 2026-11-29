import Foundation

/// One transcript record of Grok Bot (`kind` values measured on 1.2.3).
public enum GrokBotEntry: Equatable, Sendable {
    public enum RequestKind: String, Equatable, Sendable {
        case secret = "secret-request"
        case emailOffer = "email-offer"
        case userForm = "user-form"
        case widget
        case connector
    }

    public enum Role: Equatable, Sendable { case user, bot }

    public struct Meta: Equatable, Sendable {
        public let requestID: String?
        public let seq: Int
        public let at: Date?
    }

    case userMessage(Meta, text: String)
    case botText(Meta, text: String)
    /// `answered`: the secret has been provided, the email/widget has been responded to, or the widget was skipped.
    case botRequest(Meta, kind: RequestKind, label: String, answered: Bool)
    case attachment(Meta, role: Role, fileName: String)
    case notice(Meta, text: String)
    /// `event` and other unrecognized kind / message.type: the kind name is kept for diagnostics and takes no part in projection.
    case unrecognized(Meta, kind: String)

    public var meta: Meta {
        switch self {
        case .userMessage(let m, _), .botText(let m, _), .botRequest(let m, _, _, _),
             .attachment(let m, _, _), .notice(let m, _), .unrecognized(let m, _):
            m
        }
    }

    var isBotOutput: Bool {
        switch self {
        case .botText, .botRequest: true
        case .attachment(_, let role, _): role == .bot
        case .userMessage, .notice, .unrecognized: false
        }
    }

    static func decode(_ raw: [String: Any]) throws(GrokBotCacheError) -> GrokBotEntry {
        guard let kind = raw["kind"] as? String else { throw .formatMismatch("transcript entry without kind") }
        guard let seqNumber = GrokBotCacheReader.integerNumber(raw["seq"]) else {
            throw .formatMismatch("transcript entry without seq")
        }
        let meta = Meta(
            requestID: raw["requestId"] as? String,
            seq: seqNumber.intValue,
            at: GrokBotCacheReader.milliseconds(raw["timestampMs"])
        )
        switch kind {
        case "message":
            let text = raw["content"] as? String ?? ""
            return (raw["role"] as? String) == "user" ? .userMessage(meta, text: text) : .botText(meta, text: text)
        case "send-message":
            guard let message = raw["message"] as? [String: Any], let type = message["type"] as? String else {
                throw .formatMismatch("send-message without message.type")
            }
            return decodeSendMessage(meta, type: type, message: message, raw: raw)
        case "user-attachment":
            return .attachment(meta, role: .user, fileName: raw["file_name"] as? String ?? "")
        case "notice":
            return .notice(meta, text: raw["text"] as? String ?? "")
        default:
            return .unrecognized(meta, kind: kind)
        }
    }

    private static func decodeSendMessage(
        _ meta: Meta, type: String, message: [String: Any], raw: [String: Any]
    ) -> GrokBotEntry {
        let responded = raw["respondedValue"] != nil && !(raw["respondedValue"] is NSNull)
        func nested(_ key: String, _ field: String) -> String {
            (message[key] as? [String: Any])?[field] as? String ?? ""
        }
        switch type {
        case "text":
            return .botText(meta, text: message["content"] as? String ?? "")
        case "attachment":
            return .attachment(meta, role: .bot, fileName: message["file_name"] as? String ?? "")
        case RequestKind.secret.rawValue:
            return .botRequest(meta, kind: .secret, label: nested("secretRequest", "label"),
                               answered: raw["secretProvided"] as? Bool ?? false)
        case RequestKind.emailOffer.rawValue:
            return .botRequest(meta, kind: .emailOffer, label: message["summary"] as? String ?? "", answered: responded)
        case RequestKind.userForm.rawValue:
            return .botRequest(meta, kind: .userForm, label: nested("formRequest", "title"),
                               answered: responded || (raw["widgetSkipped"] as? Bool ?? false))
        case RequestKind.widget.rawValue:
            return .botRequest(meta, kind: .widget, label: nested("widget", "prompt"),
                               answered: responded || (raw["widgetSkipped"] as? Bool ?? false))
        case RequestKind.connector.rawValue:
            return .botRequest(meta, kind: .connector, label: message["connector"] as? String ?? "", answered: false)
        default:
            return .unrecognized(meta, kind: "send-message/\(type)")
        }
    }
}
