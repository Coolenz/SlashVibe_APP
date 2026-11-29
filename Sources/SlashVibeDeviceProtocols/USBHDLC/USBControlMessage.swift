import Foundation

/// Target of a control message. Every frame on address 2 is one JSON object.
public enum USBControlMessageTarget: String, Sendable, Equatable, CaseIterable, Codable {
    case screen = "ESP32P4"
    case controller = "TX"
    case receiver = "RX"
}

/// A callable control message method. The set enumerated by `sys.protocol.list` is its collection.
public struct USBControlMethod: Hashable, Codable, Sendable {
    public let target: USBControlMessageTarget
    public let name: String

    public init(target: USBControlMessageTarget, name: String) {
        self.target = target
        self.name = name
    }

    /// The first request on each connection. The device accepts no other requests until it succeeds.
    public static let hello = USBControlMethod(target: .screen, name: "sys.protocol.hello")
    /// Enumerates the methods currently registered by the firmware, at most 8 per page.
    public static let list = USBControlMethod(target: .screen, name: "sys.protocol.list")
    /// Version and ELF digest of the running application.
    public static let firmwareRead = USBControlMethod(target: .screen, name: "diag.firmware.read")
    /// Running partition, boot partition, image health and rollback evidence. The standalone Recovery registers it too.
    public static let otaInspect = USBControlMethod(target: .screen, name: "maint.ota.inspect")
}

/// A control message request. The body is encoded once at construction, and the same bytes are reused when the same request is resent.
/// The device recognizes a resend by "same id, same body" and compares while preserving member order; re-serializing may change the order and be judged `id_reused`.
public struct USBControlMessageRequest: Equatable, Sendable {
    public let id: UInt32
    public let target: USBControlMessageTarget
    public let method: String
    /// The complete JSON body, including the leading and trailing braces.
    public let body: Data

    /// `id` is non-zero; the first request on a connection is always `sys.protocol.hello` with `id=1`.
    public init(
        id: UInt32,
        target: USBControlMessageTarget,
        method: String,
        args: PluginLinkJSON = .object([:])
    ) throws {
        self.id = id
        self.target = target
        self.method = method
        self.body = try USBControlMessageCodec.encodeBody(id: id, target: target, method: method, args: args)
    }
}

/// The device's reply to a request.
public enum USBControlMessageReply: Equatable, Sendable {
    case ok(USBControlMessageResult)
    case failure(USBControlMessageFailure)
}

/// An `ok` reply.
public struct USBControlMessageResult: Equatable, Sendable {
    public let id: UInt32
    public let target: USBControlMessageTarget
    public let method: String
    /// Members of the `ok` object.
    public let fields: [String: PluginLinkJSON]

    public init(id: UInt32, target: USBControlMessageTarget, method: String, fields: [String: PluginLinkJSON]) {
        self.id = id
        self.target = target
        self.method = method
        self.fields = fields
    }
}

/// An `error` reply.
public struct USBControlMessageFailure: Equatable, Sendable {
    public let id: UInt32
    public let target: USBControlMessageTarget
    public let method: String
    public let code: String
    /// true means a read operation can be retried with a new request id after backoff within the operation deadline.
    public let retryable: Bool
    /// The current revision the device attaches on a settings conflict.
    public let revision: UInt32?

    public init(
        id: UInt32,
        target: USBControlMessageTarget,
        method: String,
        code: String,
        retryable: Bool,
        revision: UInt32? = nil
    ) {
        self.id = id
        self.target = target
        self.method = method
        self.code = code
        self.retryable = retryable
        self.revision = revision
    }
}

/// An event the device reports on its own; the request id is 0 and it corresponds to no in-flight request.
public struct USBControlMessageEvent: Equatable, Sendable {
    public let target: USBControlMessageTarget
    public let method: String
    /// Event sequence number, incrementing within a connection.
    public let sequence: UInt32
    /// Members of the `event` object.
    public let fields: [String: PluginLinkJSON]

    public init(target: USBControlMessageTarget, method: String, sequence: UInt32, fields: [String: PluginLinkJSON]) {
        self.target = target
        self.method = method
        self.sequence = sequence
        self.fields = fields
    }
}

/// The reply when the device cannot parse a frame as a request. It corresponds to no in-flight request, and the device rate-limits such replies.
public struct USBControlMessageFrameRejection: Equatable, Sendable {
    public let code: String

    public init(code: String) {
        self.code = code
    }
}

/// The decoded content of one frame body on address 2.
public enum USBControlMessageInbound: Equatable, Sendable {
    case reply(USBControlMessageReply)
    case event(USBControlMessageEvent)
    case frameRejection(USBControlMessageFrameRejection)
}

public enum USBControlMessageError: Error, Equatable, Sendable {
    /// The request id is 0. 0 is used only for device-initiated events and frame-level rejections.
    case zeroRequestID
    /// `args` is not a JSON object.
    case argsNotObject
    /// The method name is not of the form `a.b.c`: all three segments start with a lowercase letter, and the other characters are lowercase letters, digits or underscores.
    case invalidMethod(String)
    /// The body exceeds 1024 bytes.
    case bodyTooLarge(Int)
    /// The body is not exactly one valid JSON object.
    case malformedBody
    /// The target is not one of the three known targets.
    case unknownTarget(String)
    /// Invalid member combination: a reply with a request id must have exactly one of `ok` or `error`; when the request id is 0 it must be an event or a frame-level rejection.
    case invalidEnvelope
}

public enum USBControlMessageCodec {
    /// Byte limit of one control message frame body, counting only the JSON itself.
    public static let maximumBodyLength = 1024
    /// Method name the device uses when rejecting a frame it cannot parse.
    public static let frameRejectMethod = "sys.frame.reject"
    private static let methodLengthRange = 5...64

    /// Decodes the body of one frame on address 2.
    public static func decode(_ body: Data) throws -> USBControlMessageInbound {
        guard body.count <= maximumBodyLength else { throw USBControlMessageError.bodyTooLarge(body.count) }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: body)
        } catch {
            throw USBControlMessageError.malformedBody
        }
        guard let target = USBControlMessageTarget(rawValue: envelope.target) else {
            throw USBControlMessageError.unknownTarget(envelope.target)
        }
        if envelope.id == 0 {
            if let sequence = envelope.seq, case .object(let fields)? = envelope.event,
               envelope.ok == nil, envelope.error == nil {
                return .event(USBControlMessageEvent(
                    target: target, method: envelope.method, sequence: sequence, fields: fields))
            }
            if envelope.method == frameRejectMethod, let error = envelope.error,
               envelope.ok == nil, envelope.event == nil, envelope.seq == nil {
                return .frameRejection(USBControlMessageFrameRejection(code: error.code))
            }
            throw USBControlMessageError.invalidEnvelope
        }
        // A reply with a request id ends this request only with ok or error; an event member showing up here means the body was spliced wrongly.
        switch (envelope.ok, envelope.error) {
        case (.object(let fields)?, nil) where envelope.event == nil && envelope.seq == nil:
            return .reply(.ok(USBControlMessageResult(
                id: envelope.id, target: target, method: envelope.method, fields: fields)))
        case (nil, .some(let error)) where envelope.event == nil && envelope.seq == nil:
            return .reply(.failure(USBControlMessageFailure(
                id: envelope.id, target: target, method: envelope.method,
                code: error.code, retryable: error.retryable, revision: error.revision)))
        default:
            throw USBControlMessageError.invalidEnvelope
        }
    }

    /// Member order is fixed as id, target, method, args, matching the order in which the device emits replies itself.
    static func encodeBody(
        id: UInt32,
        target: USBControlMessageTarget,
        method: String,
        args: PluginLinkJSON
    ) throws -> Data {
        guard id != 0 else { throw USBControlMessageError.zeroRequestID }
        guard isValidMethod(method) else { throw USBControlMessageError.invalidMethod(method) }
        guard case .object(let members) = args else { throw USBControlMessageError.argsNotObject }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var body = Data("{\"id\":\(id),\"target\":".utf8)
        body.append(try encoder.encode(target.rawValue))
        body.append(Data(",\"method\":".utf8))
        body.append(try encoder.encode(method))
        body.append(Data(",\"args\":".utf8))
        body.append(try encoder.encode(PluginLinkJSON.object(members)))
        body.append(Data("}".utf8))
        guard body.count <= maximumBodyLength else { throw USBControlMessageError.bodyTooLarge(body.count) }
        return body
    }

    /// Consistent with the device's request validation rules, blocking requests that would certainly be rejected by `sys.frame.reject`.
    static func isValidMethod(_ method: String) -> Bool {
        guard methodLengthRange.contains(method.utf8.count) else { return false }
        var dots = 0
        var segmentStart = true
        for scalar in method.unicodeScalars {
            switch scalar {
            case "a"..."z":
                segmentStart = false
            case "." where !segmentStart:
                dots += 1
                segmentStart = true
            case "0"..."9", "_":
                // Digits and underscores may only follow the letter at the start of a segment.
                guard !segmentStart else { return false }
            default:
                return false
            }
        }
        return dots == 2 && !segmentStart
    }

    private struct Envelope: Decodable {
        let id: UInt32
        let target: String
        let method: String
        let ok: PluginLinkJSON?
        let error: Failure?
        let seq: UInt32?
        let event: PluginLinkJSON?
    }

    private struct Failure: Decodable {
        let code: String
        let retryable: Bool
        let revision: UInt32?
    }
}
