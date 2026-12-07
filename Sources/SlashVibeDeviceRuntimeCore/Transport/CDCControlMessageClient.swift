import Foundation
import SlashVibeDeviceProtocols

enum CDCControlMessageError: Error, Equatable, Sendable {
    /// `sys.protocol.hello` on this connection has not yet succeeded.
    case helloRequired
    /// No matching reply was received within the deadline. After a write request times out the result is unknown; read back the actual state first, then decide the next step.
    case timeout(method: String)
    /// The serial connection changed or the connection dropped, and the in-flight request got no reply.
    case disconnected
    /// The device ended this one with an error.
    case device(USBControlMessageFailure)
    /// The reply is a valid control message but not what this method should return.
    case malformed(method: String)
}

/// Control message client on one serial connection: assigns request numbers, sends serially, matches replies, dispatches events.
///
/// The lifecycle follows the serial connection. The device resets its control message session only when DTR is pulled low or USB disconnects, so the request number is zeroed only when
/// the serial connection changes; `reset()` is not called during a maintenance handover or while re-binding the device business session.
/// Requests are sent one at a time in call order: the device executes only one action at a time, and there are only two reply slots.
final class CDCControlMessageClient: @unchecked Sendable {
    typealias FrameWriter = @Sendable (Data) async throws -> Void

    struct Configuration: Sendable {
        /// Wait deadline of a read request. Action-type requests are given a longer deadline by the caller per the device's action deadline.
        var readTimeout: Duration
        var log: @Sendable (String) -> Void

        init(readTimeout: Duration = .milliseconds(1000), log: @escaping @Sendable (String) -> Void = { _ in }) {
            self.readTimeout = readTimeout
            self.log = log
        }
    }

    private struct Pending {
        let request: USBControlMessageRequest
        let response: CDCTimedResponse<Result<USBControlMessageReply, CDCControlMessageError>>
    }

    private let lock = NSLock()
    private let write: FrameWriter
    private let configuration: Configuration
    private let queue = CDCAsyncLock()
    private var pending: [UInt32: Pending] = [:]
    /// `hello` always uses 1; other request numbers start from 2.
    private var nextID: UInt32 = 2
    private var opened = false
    private var helloFields: [String: PluginLinkJSON]?
    /// Count of frames the device cannot parse, only increasing, zeroed by `reset()`.
    private(set) var frameRejectionCount: UInt = 0
    /// Count of address 2 bodies that cannot be decoded, only increasing, zeroed by `reset()`.
    private(set) var malformedReplyCount: UInt = 0

    /// `write` sends one complete frame to the serial port and propagates write errors unchanged.
    init(write: @escaping FrameWriter, configuration: Configuration = Configuration()) {
        self.write = write
        self.configuration = configuration
    }

    /// Complete the handshake of this connection: send `sys.protocol.hello` with `id=1` and wait for the reply.
    /// It can be retried after a timeout, and the retry uses the same request number; on a connection whose handshake already succeeded it returns the previous reply directly.
    func open(timeout: Duration? = nil) async throws -> [String: PluginLinkJSON] {
        try await serialized {
            if let fields = self.cachedHello() { return fields }
            let request = try USBControlMessageRequest(
                id: 1, target: USBControlMethod.hello.target, method: USBControlMethod.hello.name)
            let fields = try await self.exchange(request, timeout: timeout ?? self.configuration.readTimeout)
            self.lock.withLock {
                self.opened = true
                self.helloFields = fields
            }
            return fields
        }
    }

    /// Send a request and return the `ok` member. Before the handshake succeeds only `open()` may be called.
    func request(
        _ method: USBControlMethod,
        args: PluginLinkJSON = .object([:]),
        timeout: Duration? = nil,
        writer: FrameWriter? = nil
    ) async throws -> [String: PluginLinkJSON] {
        try await serialized {
            let request = try USBControlMessageRequest(
                id: self.allocateID(), target: method.target, method: method.name, args: args)
            return try await self.exchange(request, timeout: timeout ?? self.configuration.readTimeout, writer: writer)
        }
    }

    /// Enumerate all methods the device registered, following `next_cursor` through pages to the end.
    func list() async throws -> [USBControlMethod] {
        var methods: [USBControlMethod] = []
        var cursor: UInt32?
        while true {
            let args: PluginLinkJSON = cursor.map { .object(["cursor": .number(Double($0))]) } ?? .object([:])
            let page = try await request(.list, args: args)
            let next = try Self.decodeListPage(page, after: cursor, into: &methods)
            if next == nil { return methods }
            cursor = next
        }
    }

    /// Hand it the body of one frame at address 2.
    ///
    /// Device events are handed synchronously to `onEvent` within this call, not queued behind requests. The caller uses this to tag the event in the same step it is received
    /// with the connection it belongs to; if the event were queued and consumed later, a connection change in between would make it impossible to tell which generation it came from.
    func receive(_ body: Data, onEvent: (USBControlMessageEvent) -> Void) {
        let inbound: USBControlMessageInbound
        do {
            inbound = try USBControlMessageCodec.decode(body)
        } catch {
            lock.withLock { malformedReplyCount += 1 }
            configuration.log("Control message frame is not a valid message: \(error)")
            return
        }
        let receivedAt = DispatchTime.now().uptimeNanoseconds
        switch inbound {
        case .event(let event):
            onEvent(event)
        case .frameRejection(let rejection):
            lock.withLock { frameRejectionCount += 1 }
            configuration.log("Control message frame rejected by the device: \(rejection.code)")
        case .reply(let reply):
            let id: UInt32
            switch reply {
            case .ok(let result): id = result.id
            case .failure(let failure): id = failure.id
            }
            // A reply that does not match the target or method must not touch the in-flight entry: the correct reply for this one may still be on its way.
            let waiting = lock.withLock { () -> Pending? in
                guard let waiting = pending[id], Self.matches(waiting.request, reply) else { return nil }
                pending.removeValue(forKey: id)
                return waiting
            }
            guard let waiting else {
                configuration.log("Control message reply matches no pending request id=\(id)")
                return
            }
            waiting.response.record(.success(reply), receivedAt: receivedAt)
        }
    }

    /// The serial connection changed: all in-flight requests end as disconnected, and request numbers restart from `hello`.
    func reset() {
        let waiting = lock.withLock { () -> [Pending] in
            let values = Array(pending.values)
            pending.removeAll()
            opened = false
            helloFields = nil
            nextID = 2
            frameRejectionCount = 0
            malformedReplyCount = 0
            return values
        }
        for item in waiting {
            item.response.record(.failure(.disconnected), receivedAt: DispatchTime.now().uptimeNanoseconds)
        }
    }

    private func cachedHello() -> [String: PluginLinkJSON]? {
        lock.withLock { opened ? helloFields : nil }
    }

    private func allocateID() throws -> UInt32 {
        try lock.withLock { () -> UInt32 in
            guard opened else { throw CDCControlMessageError.helloRequired }
            precondition(nextID < .max, "control message request IDs exhausted for this connection")
            defer { nextID += 1 }
            return nextID
        }
    }

    private func exchange(
        _ request: USBControlMessageRequest, timeout: Duration, writer: FrameWriter? = nil
    ) async throws -> [String: PluginLinkJSON] {
        let waiting = try register(request)
        defer { _ = lock.withLock { pending.removeValue(forKey: request.id) } }
        try await (writer ?? write)(USBHDLCFrameCodec.encode(USBHDLCFrame(address: .controlMessage, body: request.body)))
        guard let reply = await waiting.response.wait(timeout: timeout) else {
            throw CDCControlMessageError.timeout(method: request.method)
        }
        switch try reply.get() {
        case .ok(let result):
            return result.fields
        case .failure(let failure):
            throw CDCControlMessageError.device(failure)
        }
    }

    private func register(_ request: USBControlMessageRequest) throws -> Pending {
        try lock.withLock { () -> Pending in
            guard opened || request.method == USBControlMethod.hello.name else {
                throw CDCControlMessageError.helloRequired
            }
            let waiting = Pending(
                request: request,
                response: CDCTimedResponse()
            )
            pending[request.id] = waiting
            return waiting
        }
    }

    /// Requests are sent one at a time: between getting the send permission and the end of the reply, other requests wait in the queue.
    private func serialized<Value: Sendable>(_ body: @Sendable () async throws -> Value) async throws -> Value {
        _ = try await queue.acquireCancellable(priority: .control)
        let value: Value
        do {
            value = try await body()
        } catch {
            await queue.release()
            throw error
        }
        await queue.release()
        return value
    }

    /// Returns the cursor of the next page; `nil` means this is already the last page.
    private static func decodeListPage(
        _ page: [String: PluginLinkJSON],
        after cursor: UInt32?,
        into methods: inout [USBControlMethod]
    ) throws -> UInt32? {
        let malformed = CDCControlMessageError.malformed(method: USBControlMethod.list.name)
        guard case .array(let items)? = page["items"] else { throw malformed }
        for item in items {
            guard case .object(let members) = item,
                  case .string(let target)? = members["target"],
                  case .string(let name)? = members["method"],
                  let target = USBControlMessageTarget(rawValue: target) else { throw malformed }
            methods.append(USBControlMethod(target: target, name: name))
        }
        switch page["next_cursor"] {
        case nil:
            return nil
        case .number(let value)?:
            // The cursor must move forward, otherwise the device and the host would loop on the same page.
            guard let next = UInt32(exactly: value), next > (cursor ?? 0) else { throw malformed }
            return next
        default:
            throw malformed
        }
    }

    private static func matches(_ request: USBControlMessageRequest, _ reply: USBControlMessageReply) -> Bool {
        switch reply {
        case .ok(let result):
            return result.target == request.target && result.method == request.method
        case .failure(let failure):
            return failure.target == request.target && failure.method == request.method
        }
    }
}
