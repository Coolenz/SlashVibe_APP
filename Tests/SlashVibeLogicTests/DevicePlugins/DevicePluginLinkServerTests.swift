import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

// Real loopback acceptance: NWListener server × URLSession WebSocketTask client.
// Contract: docs/modules/EmbeddedSystemIntegration/plugin-link-v1.md"Connection and handshake".
@Suite(.serialized)
struct DevicePluginLinkServerTests {
    actor EventCollector {
        private(set) var events: [DevicePluginConnectionEvent] = []

        func collect(_ stream: AsyncStream<DevicePluginConnectionEvent>) {
            Task {
                for await event in stream {
                    await self.append(event)
                }
            }
        }

        private func append(_ event: DevicePluginConnectionEvent) {
            events.append(event)
        }

        func contains(_ event: DevicePluginConnectionEvent) -> Bool {
            events.contains(event)
        }

        func count(_ event: DevicePluginConnectionEvent) -> Int {
            events.filter { $0 == event }.count
        }
    }

    actor StreamCollector<Element: Equatable> {
        private(set) var events: [Element] = []

        func collect(_ stream: AsyncStream<Element>) {
            Task {
                for await event in stream {
                    await self.append(event)
                }
            }
        }

        private func append(_ event: Element) {
            events.append(event)
        }

        func contains(_ event: Element) -> Bool {
            events.contains(event)
        }

        func count(_ event: Element) -> Int {
            events.filter { $0 == event }.count
        }
    }

    private func waitUntil(
        timeout: TimeInterval = 10,
        _ condition: @escaping () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while clock.now < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition not met within \(timeout)s")
    }

    actor Counter {
        private(set) var count = 0

        func increment() {
            count += 1
        }
    }

    /// Server used by tests: the heartbeat interval and timeout are enlarged far beyond the duration of one case, so assertions on downstream frames
    /// are not interleaved by ping; heartbeat cases pass in short durations separately.
    private func makeServer(
        heartbeatInterval: TimeInterval = 60,
        heartbeatTimeout: TimeInterval = 60
    ) -> DevicePluginLinkServer {
        DevicePluginLinkServer(configuration: .init(
            heartbeatIntervalSeconds: heartbeatInterval,
            heartbeatTimeoutSeconds: heartbeatTimeout))
    }

    /// Starts the server and issues an access point for a plugin: the token is minted by the server at admit.
    private func startServer(
        _ server: DevicePluginLinkServer,
        pluginID: String = "plug.a"
    ) async throws -> (port: UInt16, token: String) {
        let port = try await server.start()
        guard let endpoint = await server.admit(pluginID: pluginID) else {
            Issue.record("admit returned no endpoint")
            throw URLError(.unknown)
        }
        return (port, endpoint.token)
    }

    private func makeClient(port: UInt16) -> URLSessionWebSocketTask {
        let task = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/")!)
        task.resume()
        return task
    }

    private func sendJSON(
        _ task: URLSessionWebSocketTask,
        _ payload: [String: Any]
    ) async throws {
        let data = try JSONSerialization.data(withJSONObject: payload)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func sendRaw(_ task: URLSessionWebSocketTask, _ text: String) async throws {
        try await task.send(.string(text))
    }

    @discardableResult
    private func receiveText(_ task: URLSessionWebSocketTask) async throws -> String {
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return text
        case .data:
            throw URLError(.badServerResponse)
        @unknown default:
            throw URLError(.badServerResponse)
        }
    }

    @discardableResult
    private func receiveData(_ task: URLSessionWebSocketTask) async throws -> Data {
        let message = try await task.receive()
        switch message {
        case .data(let data):
            return data
        case .string:
            throw URLError(.badServerResponse)
        @unknown default:
            throw URLError(.badServerResponse)
        }
    }

    @Test
    func pageMessagesAndViewsAreDecodedAndForwarded() async throws {
        let server = makeServer()
        let collector = EventCollector()
        await collector.collect(await server.makeConnectionEventsStream())
        let (port, token) = try await startServer(server)
        let client = makeClient(port: port)
        try await sendJSON(client, ["op": "hello", "protocolVersion": 1, "token": token])
        _ = try await receiveText(client)
        try await sendJSON(client, ["op": "ready"])
        try await waitUntil { await collector.contains(.connected(pluginID: "plug.a")) }

        var pages = server.pageEvents.makeAsyncIterator()
        try await sendJSON(client, ["op": "pagePost", "data": ["type": "todo.items", "count": 2]])
        #expect(await pages.next() == .pagePost(pluginID: "plug.a",
                                                data: .object(["type": .string("todo.items"), "count": .number(2)])))
        try await sendJSON(client, ["op": "badge", "text": "123456789012"])
        #expect(await pages.next() == .badge(pluginID: "plug.a", text: "12345678"))

        var views = server.viewEvents.makeAsyncIterator()
        try await sendJSON(client, ["op": "displayView", "tree": ["type": "text", "text": "Hi", "style": "title"]])
        #expect(await views.next() == DevicePluginViewEvent(pluginID: "plug.a", view: .text("Hi", style: .title, tone: .normal)))

        await server.sendPageMessage(.string("from page"), to: "plug.a")
        #expect(try await receiveText(client).contains(#""op":"pageMessage""#))

        // A component tree that cannot be decoded is a payload-level error: the reply frame is rejected, the connection stays, and the next compliant tree is forwarded as usual.
        try await sendJSON(client, ["op": "displayView", "tree": ["type": "video"]])
        let rejection = try await receiveText(client)
        #expect(rejection.contains(#""op":"displayFrameRejected""#))
        #expect(rejection.contains(#""reason":"invalidView""#))
        try await sendJSON(client, ["op": "displayView", "tree": ["type": "text", "text": "Again"]])
        #expect(await views.next() == DevicePluginViewEvent(pluginID: "plug.a", view: .text("Again", style: .body, tone: .normal)))
        #expect(await !collector.contains(.closed(pluginID: "plug.a")))
        await server.stop()
    }

    @Test
    func validHelloGetsHelloAckAndEvents() async throws {
        let server = makeServer()
        let collector = EventCollector()
        await collector.collect(await server.makeConnectionEventsStream())
        let (port, token) = try await startServer(server)

        let client = makeClient(port: port)
        try await sendJSON(client, ["op": "hello", "protocolVersion": 1, "token": token])
        let ack = try await receiveText(client)
        #expect(ack.contains("helloAck"))
        #expect(ack.contains("\"protocolVersion\":1"))
        #expect(ack.contains(
            "\"capabilities\":[\"display\",\"input\",\"mic\",\"speaker\",\"page\",\"view\"]"))
        try await waitUntil { await collector.contains(.connected(pluginID: "plug.a")) }

        client.cancel(with: .goingAway, reason: nil)
        try await waitUntil { await collector.contains(.closed(pluginID: "plug.a")) }
        await server.stop()
    }

    @Test
    func badTokenIsRejectedAndClosed() async throws {
        let server = makeServer()
        let (port, token) = try await startServer(server)

        let client = makeClient(port: port)
        try await sendJSON(client, ["op": "hello", "protocolVersion": 1, "token": "wrong"])
        let errorFrame = try await receiveText(client)
        #expect(errorFrame.contains("unauthorized"))
        // After the error frame the server closes the connection: the following receive ends in failure.
        await #expect(throws: (any Error).self) {
            _ = try await self.receiveText(client)
        }
        await server.stop()
    }

    @Test
    func unsupportedVersionIsRejected() async throws {
        let server = makeServer()
        let (port, token) = try await startServer(server)

        let client = makeClient(port: port)
        try await sendJSON(client, ["op": "hello", "protocolVersion": 99, "token": token])
        let errorFrame = try await receiveText(client)
        #expect(errorFrame.contains("unsupportedVersion"))
        await server.stop()
    }

    @Test
    func garbageFrameIsRejectedAsInvalidMessage() async throws {
        let server = makeServer()
        let (port, token) = try await startServer(server)

        let client = makeClient(port: port)
        try await sendRaw(client, "not json at all")
        let errorFrame = try await receiveText(client)
        #expect(errorFrame.contains("invalidMessage"))
        await server.stop()
    }

    @Test
    func newConnectionSupersedesOldForSamePlugin() async throws {
        let server = makeServer()
        let collector = EventCollector()
        await collector.collect(await server.makeConnectionEventsStream())
        let (port, token) = try await startServer(server)

        let first = makeClient(port: port)
        try await sendJSON(first, ["op": "hello", "protocolVersion": 1, "token": token])
        #expect(try await receiveText(first).contains("helloAck"))

        let second = makeClient(port: port)
        try await sendJSON(second, ["op": "hello", "protocolVersion": 1, "token": token])
        #expect(try await receiveText(second).contains("helloAck"))

        // The old connection is superseded: its following receive fails, and no closed event is produced.
        await #expect(throws: (any Error).self) {
            _ = try await self.receiveText(first)
        }
        try await waitUntil { await collector.count(.connected(pluginID: "plug.a")) == 2 }
        #expect(await collector.contains(.closed(pluginID: "plug.a")) == false)

        second.cancel(with: .goingAway, reason: nil)
        try await waitUntil { await collector.contains(.closed(pluginID: "plug.a")) }
        await server.stop()
    }

    // MARK: - Messages after handshake (plugin-link-v1"Message catalog")

    /// Handshake + consume helloAck: a connected, not-yet-ready client.
    private func makeAuthenticatedClient(port: UInt16, token: String) async throws -> URLSessionWebSocketTask {
        let client = makeClient(port: port)
        try await sendJSON(client, ["op": "hello", "protocolVersion": 1, "token": token])
        _ = try await receiveText(client)
        return client
    }

    /// Send ready after the handshake: the admission precondition for business messages.
    private func makeReadyClient(port: UInt16, token: String) async throws -> URLSessionWebSocketTask {
        let client = try await makeAuthenticatedClient(port: port, token: token)
        try await sendJSON(client, ["op": "ready"])
        return client
    }

    @Test
    func displayStartAfterHelloYieldsControlEvent() async throws {
        let server = makeServer()
        let collector = StreamCollector<DevicePluginControlEvent>()
        await collector.collect(server.controlEvents)
        let (port, token) = try await startServer(server)

        let client = try await makeReadyClient(port: port, token: token)
        try await sendJSON(client, ["op": "displayStart", "fps": 45])
        try await waitUntil {
            await collector.contains(.displayStartRequested(pluginID: "plug.a", fps: 45))
        }

        try await sendJSON(client, ["op": "displayStop"])
        try await waitUntil {
            await collector.contains(.displayStopRequested(pluginID: "plug.a"))
        }
        await server.stop()
    }

    @Test
    func binaryDisplayFrameYieldsFrameEvent() async throws {
        let server = makeServer()
        let collector = StreamCollector<DevicePluginFrameEvent>()
        await collector.collect(server.frameEvents)
        let (port, token) = try await startServer(server)

        let client = try await makeReadyClient(port: port, token: token)
        let jpeg = DevicePluginDisplayFrameFixture.baselineJPEG()
        try await client.send(.data(Data([PluginLinkBinaryOp.displayFrame]) + jpeg))
        try await waitUntil {
            await collector.contains(DevicePluginFrameEvent(pluginID: "plug.a", jpeg: jpeg))
        }
        await server.stop()
    }

    @Test
    func binaryForwardingSustainsTheReceiveLoop() async throws {
        let server = makeServer()
        let frameCollector = StreamCollector<DevicePluginFrameEvent>()
        await frameCollector.collect(server.frameEvents)
        let (port, token) = try await startServer(server)

        let client = try await makeReadyClient(port: port, token: token)
        let jpeg = DevicePluginDisplayFrameFixture.baselineJPEG()
        let last = jpeg + Data([0x00])
        try await client.send(.data(Data([PluginLinkBinaryOp.displayFrame]) + jpeg))
        try await client.send(.data(Data([PluginLinkBinaryOp.displayFrame]) + jpeg))
        // The third binary frame is the criterion: if the read loop exits early after the first forward, later frames do not reach the event stream.
        try await client.send(.data(Data([PluginLinkBinaryOp.displayFrame]) + last))
        try await waitUntil {
            await frameCollector.contains(DevicePluginFrameEvent(pluginID: "plug.a", jpeg: last))
        }
        await server.stop()
    }

    @Test
    func binarySpeakerPCMYieldsPCMEvent() async throws {
        let server = makeServer()
        let collector = StreamCollector<DevicePluginSpeakerPCMEvent>()
        await collector.collect(server.speakerPCMEvents)
        let (port, token) = try await startServer(server)

        let client = try await makeReadyClient(port: port, token: token)
        let pcm = Data([0x01, 0x00, 0x02, 0x00])
        try await client.send(.data(Data([PluginLinkBinaryOp.speakerPCM]) + pcm))
        try await waitUntil {
            await collector.contains(DevicePluginSpeakerPCMEvent(pluginID: "plug.a", pcm: pcm))
        }
        await server.stop()
    }

    @Test
    func joystickEventIsDeliveredDownstream() async throws {
        let server = makeServer()
        let (port, token) = try await startServer(server)
        let client = try await makeReadyClient(port: port, token: token)

        await server.sendJoystickEvent(
            DevicePluginJoystickEvent(
                fact: .direction(.left),
                sequence: 7,
                eventTimeMilliseconds: 12_345,
                generation: 3),
            to: "plug.a")
        let frame = try await receiveText(client)
        #expect(frame.contains("\"op\":\"joystickState\""))
        #expect(frame.contains("\"direction\":\"left\""))
        #expect(frame.contains("\"sequence\":7"))
        #expect(frame.contains("\"eventTimeMs\":12345"))
        #expect(frame.contains("\"generation\":3"))
        // Fields that are not this fact default to absent.
        #expect(!frame.contains("reset"))

        // A plugin with no active connection: silently dropped (no error path -- the error surface is only session-level).
        await server.sendJoystickEvent(
            DevicePluginJoystickEvent(
                fact: .reset,
                sequence: 8,
                eventTimeMilliseconds: 1,
                generation: 4),
            to: "plug.nobody")

        client.cancel(with: .goingAway, reason: nil)
        await server.stop()
    }

    @Test
    func keyEventIsDeliveredDownstream() async throws {
        let server = makeServer()
        let (port, token) = try await startServer(server)
        let client = try await makeReadyClient(port: port, token: token)

        await server.sendKeyEvent(
            DevicePluginKeyEvent(
                key: .key2,
                pressed: true,
                sequence: 7,
                eventTimeMilliseconds: 12_345,
                generation: 3),
            to: "plug.a")
        let frame = try await receiveText(client)
        #expect(frame.contains("\"op\":\"keyState\""))
        #expect(frame.contains("\"key\":2"))
        #expect(frame.contains("\"pressed\":true"))
        #expect(frame.contains("\"sequence\":7"))
        #expect(frame.contains("\"eventTimeMs\":12345"))
        #expect(frame.contains("\"generation\":3"))

        // A plugin with no active connection: silently dropped (no error path -- the error surface is only session-level).
        await server.sendKeyEvent(
            DevicePluginKeyEvent(
                key: .key1,
                pressed: false,
                sequence: 8,
                eventTimeMilliseconds: 1,
                generation: 4),
            to: "plug.nobody")

        client.cancel(with: .goingAway, reason: nil)
        await server.stop()
    }

    @Test
    func unknownBinaryOpIsInvalidMessage() async throws {
        let server = makeServer()
        let (port, token) = try await startServer(server)

        let client = try await makeReadyClient(port: port, token: token)
        try await client.send(.data(Data([0x04, 0xFF, 0xD9])))
        let errorFrame = try await receiveText(client)
        #expect(errorFrame.contains("invalidMessage"))
        await #expect(throws: (any Error).self) {
            _ = try await self.receiveText(client)
        }
        await server.stop()
    }

    @Test
    func micSubscribeAndUnsubscribeYieldControlEvents() async throws {
        let server = makeServer()
        let collector = StreamCollector<DeviceMicCommandEvent>()
        await collector.collect(server.micEvents)
        let (port, token) = try await startServer(server)

        let client = try await makeReadyClient(port: port, token: token)
        try await sendJSON(client, ["op": "micSubscribe", "source": "deviceMic"])
        try await waitUntil {
            await collector.contains(.subscribeRequested(pluginID: "plug.a", origin: .deviceMic))
        }
        // Repeated subscribe and unsubscribe without subscription are both purely forwarded without disconnecting (the subscription surface is idempotent, and arbitration is in the host admission coordinator).
        try await sendJSON(client, ["op": "micSubscribe", "source": "deviceMic"])
        try await sendJSON(client, ["op": "micUnsubscribe"])
        try await waitUntil {
            let subscribeCount = await collector.count(.subscribeRequested(pluginID: "plug.a", origin: .deviceMic))
            let unsubscribed = await collector.contains(.unsubscribeRequested(pluginID: "plug.a"))
            return subscribeCount == 2 && unsubscribed
        }
        await server.stop()
    }

    @Test
    func micNoticeAndAudioFrameAreDeliveredDownstream() async throws {
        let server = makeServer()
        let (port, token) = try await startServer(server)
        let client = try await makeReadyClient(port: port, token: token)

        await server.sendMicNotice(.subscribed(format: .linear16Mono16k, origin: .systemMic), to: "plug.a")
        let subscribed = try await receiveText(client)
        #expect(subscribed.contains("\"op\":\"micSubscribed\""))
        #expect(subscribed.contains("\"sampleRate\":16000"))
        #expect(subscribed.contains("\"encoding\":\"linear16\""))
        #expect(subscribed.contains("\"source\":\"systemMic\""))

        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        await server.sendMicAudio(pcm, to: "plug.a")
        let frame = try await receiveData(client)
        #expect(frame == Data([PluginLinkBinaryOp.micAudioFrame]) + pcm)

        await server.sendMicNotice(.stopped(.interrupted), to: "plug.a")
        let stopped = try await receiveText(client)
        #expect(stopped.contains("\"op\":\"micStopped\""))
        #expect(stopped.contains("\"reason\":\"interrupted\""))

        // A plugin with no active connection: silently dropped.
        await server.sendMicNotice(.denied(.permissionDenied), to: "plug.nobody")
        await server.sendMicAudio(pcm, to: "plug.nobody")

        client.cancel(with: .goingAway, reason: nil)
        await server.stop()
    }

    @Test
    func sendDisplayNoticeDeliversWireJSON() async throws {
        let server = makeServer()
        let (port, token) = try await startServer(server)

        let client = try await makeReadyClient(port: port, token: token)
        await server.sendDisplayNotice(
            .started(parameters: DevicePluginDisplayParameters.current, fps: 30),
            to: "plug.a")
        let notice = try await receiveText(client)
        #expect(notice.contains("\"op\":\"displayStarted\""))
        #expect(notice.contains("\"width\":480"))
        #expect(notice.contains("\"fps\":30"))

        await server.sendDisplayNotice(.frameRejected(.progressive), to: "plug.a")
        let rejected = try await receiveText(client)
        #expect(rejected.contains("\"op\":\"displayFrameRejected\""))
        #expect(rejected.contains("\"reason\":\"progressive\""))
        await server.stop()
    }

    // MARK: - Lifecycle messages (plugin-link-v1"Lifecycle messages")

    @Test
    func readyIsRequiredBeforeBusinessMessagesAndRedundantLifecycleMessagesAreIgnored() async throws {
        let server = makeServer()
        let connections = EventCollector()
        await connections.collect(await server.makeConnectionEventsStream())
        let controls = StreamCollector<DevicePluginControlEvent>()
        await controls.collect(server.controlEvents)
        let (port, token) = try await startServer(server)

        // Sending a business message before ready: a protocol violation, disconnect.
        let premature = try await makeAuthenticatedClient(port: port, token: token)
        try await sendJSON(premature, ["op": "displayStart", "fps": 30])
        #expect(try await receiveText(premature).contains("invalidMessage"))
        await #expect(throws: (any Error).self) {
            _ = try await self.receiveText(premature)
        }

        let client = try await makeAuthenticatedClient(port: port, token: token)
        try await sendJSON(client, ["op": "ready"])
        try await waitUntil { await connections.contains(.ready(pluginID: "plug.a")) }
        try await sendJSON(client, ["op": "displayStart", "fps": 30])
        try await waitUntil {
            await controls.contains(.displayStartRequested(pluginID: "plug.a", fps: 30))
        }

        // A repeated ready carries no new information: no disconnect, no repeated report, and the connection handles business messages as usual.
        try await sendJSON(client, ["op": "ready"])
        try await sendJSON(client, ["op": "ready"])
        try await sendJSON(client, ["op": "displayStop"])
        try await waitUntil { await controls.contains(.displayStopRequested(pluginID: "plug.a")) }
        #expect(await connections.count(.ready(pluginID: "plug.a")) == 1)

        // A pong before ready is likewise just ignored and does not affect the following ready.
        let chatty = try await makeAuthenticatedClient(port: port, token: token)
        try await sendJSON(chatty, ["op": "pong"])
        try await sendJSON(chatty, ["op": "ready"])
        try await waitUntil { await connections.count(.ready(pluginID: "plug.a")) == 2 }
        chatty.cancel(with: .goingAway, reason: nil)
        await server.stop()
    }

    @Test
    func answeredPingsKeepTheConnectionHealthy() async throws {
        let server = makeServer(heartbeatInterval: 0.05, heartbeatTimeout: 0.2)
        let connections = EventCollector()
        await connections.collect(await server.makeConnectionEventsStream())
        let (port, token) = try await startServer(server)
        let client = try await makeReadyClient(port: port, token: token)

        let pongs = Counter()
        let reader = Task {
            while true {
                do {
                    if try await receiveText(client).contains(#""op":"ping""#) {
                        await pongs.increment()
                        try await sendJSON(client, ["op": "pong"])
                    }
                } catch {
                    return
                }
            }
        }
        try await Task.sleep(for: .milliseconds(150))
        // A pong received when no answer is awaited is not counted as a violation: of these two and the reader task's answer to the same ping
        // one must be extra, and the connection and heartbeat carry on as usual.
        try await sendJSON(client, ["op": "pong"])
        try await sendJSON(client, ["op": "pong"])
        try await Task.sleep(for: .milliseconds(250))
        // The assertion must be made while the client is still connected: the client closing itself also produces a closed event.
        #expect(await pongs.count >= 3)
        #expect(await connections.contains(.heartbeatTimedOut(pluginID: "plug.a")) == false)
        #expect(await connections.contains(.closed(pluginID: "plug.a")) == false)
        client.cancel(with: .goingAway, reason: nil)
        _ = await reader.result
        await server.stop()
    }

    @Test
    func missingPongTimesOutAndTheConnectionGoesInert() async throws {
        let server = makeServer(heartbeatInterval: 0.05, heartbeatTimeout: 0.05)
        let connections = EventCollector()
        await connections.collect(await server.makeConnectionEventsStream())
        let controls = StreamCollector<DevicePluginControlEvent>()
        await controls.collect(server.controlEvents)
        let (port, token) = try await startServer(server)
        let client = try await makeReadyClient(port: port, token: token)

        // No pong sent: the host only reports the timeout and keeps the connection -- the process is ended by process management, and the connection closes with it.
        try await waitUntil { await connections.contains(.heartbeatTimedOut(pluginID: "plug.a")) }
        #expect(await connections.contains(.closed(pluginID: "plug.a")) == false)

        // Arrivals after the timeout are no longer handled: business messages do not enter the control flow.
        try await sendJSON(client, ["op": "displayStop"])
        try await Task.sleep(for: .milliseconds(150))
        #expect(await controls.count(.displayStopRequested(pluginID: "plug.a")) == 0)
        client.cancel(with: .goingAway, reason: nil)
        await server.stop()
    }

    @Test
    func shutdownReachesThePluginAndDropsItsLaterMessages() async throws {
        let server = makeServer(heartbeatInterval: 0.05, heartbeatTimeout: 0.05)
        let connections = EventCollector()
        await connections.collect(await server.makeConnectionEventsStream())
        let controls = StreamCollector<DevicePluginControlEvent>()
        await controls.collect(server.controlEvents)
        let (port, token) = try await startServer(server)
        let client = try await makeReadyClient(port: port, token: token)

        #expect(await server.sendShutdown(to: "plug.a"))
        #expect(try await receiveText(client) == #"{"op":"shutdown"}"#)

        // After shutdown is sent: arrivals are dropped and the heartbeat stops (a plugin cleaning up is not misjudged as hung).
        try await sendJSON(client, ["op": "displayStart", "fps": 30])
        try await Task.sleep(for: .milliseconds(300))
        #expect(await controls.count(.displayStartRequested(pluginID: "plug.a", fps: 30)) == 0)
        #expect(await connections.contains(.heartbeatTimedOut(pluginID: "plug.a")) == false)

        // A plugin with no active connection: cannot be reached, and the caller escalates directly to a signal.
        #expect(await server.sendShutdown(to: "plug.nobody") == false)
        client.cancel(with: .goingAway, reason: nil)
        await server.stop()
    }
}
