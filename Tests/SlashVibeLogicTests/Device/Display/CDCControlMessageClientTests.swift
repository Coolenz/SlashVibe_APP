import Foundation
import Testing
import SlashVibeDeviceProtocols
@testable import SlashVibeDeviceRuntimeCore

/// Contract tests for the control message client: request id, handshake, reply matching, serial sending, reset on disconnect, page turning and events.
@Suite
struct CDCControlMessageClientTests {
    private static let firmwareRead = USBControlMethod(target: .screen, name: "diag.firmware.read")
    private static let deviceRead = USBControlMethod(target: .screen, name: "diag.device.read")
    private static let applySettings = USBControlMethod(target: .screen, name: "settings.screen.apply")
    private static let batteryRead = USBControlMethod(target: .controller, name: "status.battery.read")

    @Test
    func helloIsTheFirstRequestAndLaterRequestNumbersOnlyIncrease() async throws {
        let device = ControlDevice()
        device.reply = { request in return [Self.ok(request, "{}")] }
        let client = makeClient(device)

        _ = try await client.open(timeout: .milliseconds(20))
        _ = try await client.request(Self.firmwareRead)
        _ = try await client.request(.list)
        _ = try await client.open(timeout: .milliseconds(20))

        #expect(device.requests.map(\.id) == [1, 2, 3])
        #expect(device.requests.map(\.method) == ["sys.protocol.hello", "diag.firmware.read", "sys.protocol.list"])
    }

    @Test
    func requestsBeforeHelloAreRefused() async throws {
        let device = ControlDevice()
        let client = makeClient(device)

        await #expect(throws: CDCControlMessageError.helloRequired) {
            try await client.request(Self.firmwareRead)
        }
        #expect(device.requests.isEmpty)
    }

    @Test
    func onlyTheReplyWithMatchingNumberTargetAndMethodCompletesTheRequest() async throws {
        let device = ControlDevice()
        device.reply = { request in
            [
                Data(#"{"id":99,"target":"ESP32P4","method":"diag.firmware.read","ok":{"sha256":"other"}}"#.utf8),
                Data(#"{"id":\#(request.id),"target":"TX","method":"diag.firmware.read","ok":{}}"#.utf8),
                Data(#"{"id":\#(request.id),"target":"ESP32P4","method":"diag.device.read","ok":{}}"#.utf8),
                Self.ok(request, #"{"version":"0.3.186"}"#),
            ]
        }
        let client = makeClient(device)
        _ = try await client.open(timeout: .milliseconds(20))

        let fields = try await client.request(Self.firmwareRead)

        #expect(fields["version"] == .string("0.3.186"))
    }

    @Test
    func aDeviceFailureCarriesTheWholeError() async throws {
        let device = ControlDevice()
        device.reply = { request in
            guard request.method == "settings.screen.apply" else { return [Self.ok(request, "{}")] }
            return [Data(#"{"id":\#(request.id),"target":"ESP32P4","method":"settings.screen.apply","error":{"code":"conflict","retryable":false,"revision":12}}"#.utf8)]
        }
        let client = makeClient(device)
        _ = try await client.open(timeout: .milliseconds(20))

        await #expect(throws: CDCControlMessageError.device(USBControlMessageFailure(
            id: 2, target: .screen, method: "settings.screen.apply",
            code: "conflict", retryable: false, revision: 12))) {
            try await client.request(Self.applySettings)
        }
    }

    @Test
    func listFollowsEveryPageCursorInOrder() async throws {
        let device = ControlDevice()
        device.reply = { request in
            switch request.args {
            case .object(let members) where members["cursor"] == nil:
                return [Self.ok(request,
                    #"{"items":[{"target":"ESP32P4","method":"sys.protocol.hello"},{"target":"ESP32P4","method":"sys.protocol.list"}],"next_cursor":2}"#)]
            default:
                return [Self.ok(request, #"{"items":[{"target":"TX","method":"status.battery.read"}]}"#)]
            }
        }
        let client = makeClient(device)
        _ = try await client.open(timeout: .milliseconds(20))

        let methods = try await client.list()

        #expect(methods == [.hello, .list, Self.batteryRead])
        #expect(device.requests.last?.args == .object(["cursor": .number(2)]))
    }

    @Test
    func listRejectsACursorThatDoesNotMoveForward() async throws {
        let device = ControlDevice()
        device.reply = { request in
            return [Self.ok(request, #"{"items":[{"target":"TX","method":"status.battery.read"}],"next_cursor":0}"#)]
        }
        let client = makeClient(device)
        _ = try await client.open(timeout: .milliseconds(20))

        await #expect(throws: CDCControlMessageError.malformed(method: "sys.protocol.list")) {
            try await client.list()
        }
        #expect(device.requests.count == 2)
    }

    @Test
    func aNewConnectionFailsInFlightRequestsAndRestartsFromHello() async throws {
        let device = ControlDevice()
        device.reply = { request in request.method == "diag.hang.read" ? [] : [Self.ok(request, "{}")] }
        let client = makeClient(device)
        _ = try await client.open(timeout: .milliseconds(20))

        let hanging = Task { try await client.request(USBControlMethod(target: .screen, name: "diag.hang.read")) }
        try await waitUntil { device.requests.count == 2 }
        client.reset()
        await #expect(throws: CDCControlMessageError.disconnected) { try await hanging.value }

        _ = try await client.open(timeout: .milliseconds(20))
        #expect(device.requests.map(\.id) == [1, 2, 1])
    }

    @Test
    func requestsAreSentOneAtATime() async throws {
        let device = ControlDevice()
        device.reply = { request in request.method == "diag.slow.read" ? [] : [Self.ok(request, "{}")] }
        let client = makeClient(device)
        _ = try await client.open(timeout: .milliseconds(20))

        let slow = Task { try await client.request(USBControlMethod(target: .screen, name: "diag.slow.read")) }
        try await waitUntil { device.requests.count == 2 }
        let queued = Task { try await client.request(Self.firmwareRead) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(device.requests.count == 2)

        client.receive(Self.ok(device.requests[1], "{}"), onEvent: { _ in })
        #expect(try await queued.value.isEmpty)
        #expect(try await slow.value.isEmpty)
        #expect(device.requests.map(\.id) == [1, 2, 3])
    }

    @Test
    func eventsFrameRejectionsAndMalformedFramesLeaveTheRequestPending() async throws {
        let device = ControlDevice()
        device.reply = { request in
            guard request.method == "diag.device.read" else { return [Self.ok(request, "{}")] }
            return [
                Data(#"{"id":0,"target":"TX","method":"status.battery.changed","seq":7,"event":{"freshness":"fresh","valid":true,"percent":80,"charging":false,"external_power":false,"age_ms":250}}"#.utf8),
                Data(#"{"id":0,"target":"ESP32P4","method":"sys.frame.reject","error":{"code":"bad_frame","retryable":false}}"#.utf8),
                Data("not json".utf8),
                Self.ok(request, "{}"),
            ]
        }
        let client = makeClient(device)
        let events = EventRecorder()
        device.attach(client, onEvent: events.record)
        _ = try await client.open(timeout: .milliseconds(20))

        _ = try await client.request(Self.deviceRead)

        // An event is delivered when the frame carrying it is processed, without waiting for this request's reply.
        #expect(events.values == [USBControlMessageEvent(
            target: .controller, method: "status.battery.changed", sequence: 7,
            fields: [
                "freshness": .string("fresh"), "valid": .bool(true), "percent": .number(80),
                "charging": .bool(false), "external_power": .bool(false), "age_ms": .number(250),
            ])])
        #expect(client.frameRejectionCount == 1)
        #expect(client.malformedReplyCount == 1)
    }

    private func makeClient(_ device: ControlDevice) -> CDCControlMessageClient {
        let client = CDCControlMessageClient(write: { try await device.write($0) })
        device.attach(client)
        return client
    }

    /// Polls until the condition holds; records a failure if still not true after 10 ms x 500 attempts.
    private func waitUntil(_ condition: @Sendable () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition was not met within 5 s")
    }

    private static func ok(_ request: ControlDevice.Request, _ fields: String) -> Data {
        Data(#"{"id":\#(request.id),"target":"\#(request.target)","method":"\#(request.method)","ok":\#(fields)}"#.utf8)
    }
}

/// Address 2 device stand-in: decodes requests sent to it and replies with frames per script; an empty reply means the device stays silent.
private final class ControlDevice: @unchecked Sendable {
    struct Request: Decodable {
        let id: UInt32
        let target: String
        let method: String
        let args: PluginLinkJSON
    }

    private let lock = NSLock()
    private(set) var requests: [Request] = []
    private weak var client: CDCControlMessageClient?
    private var eventHandler: (USBControlMessageEvent) -> Void = { _ in }
    var reply: @Sendable (Request) -> [Data] = { _ in return [] }

    func attach(
        _ client: CDCControlMessageClient,
        onEvent: @escaping (USBControlMessageEvent) -> Void = { _ in }
    ) {
        lock.withLock {
            self.client = client
            self.eventHandler = onEvent
        }
    }

    func write(_ data: Data) async throws {
        var decoder = USBHDLCFrameDecoder()
        let frames = decoder.append(data)
        guard frames.count == 1, let frame = frames.first, frame.address == .controlMessage,
              let request = try? JSONDecoder().decode(Request.self, from: frame.body) else {
            Issue.record("the client did not send exactly one control message frame")
            return
        }
        let (client, onEvent) = lock.withLock { () -> (CDCControlMessageClient?, (USBControlMessageEvent) -> Void) in
            requests.append(request)
            return (self.client, self.eventHandler)
        }
        for body in reply(request) { client?.receive(body, onEvent: onEvent) }
    }
}

private final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [USBControlMessageEvent] = []

    var values: [USBControlMessageEvent] { lock.withLock { stored } }

    func record(_ event: USBControlMessageEvent) {
        lock.withLock { stored.append(event) }
    }
}
